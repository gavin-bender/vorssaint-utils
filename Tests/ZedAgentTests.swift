// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import SQLite3

/// Tests Zed native `threads.db` and `sidebar_threads` + Antigravity ACP transcript reading.
enum ZedAgentTests {
    static func run(_ suite: TestSuite) {
        discoveryAndRoots(suite)
        nativeThreadsAndDeltas(suite)
        antigravitySidebarAndStreaming(suite)
        antigravityLimitsParsing(suite)
        codexCreditsParsingAndFormatting(suite)
        archiveExcludesZed(suite)
        pathTraversalRejected(suite)
    }

    private static func discoveryAndRoots(_ suite: TestSuite) {
        let home = tempDir("roots")
        defer { try? FileManager.default.removeItem(at: home) }
        let threadsDir = home.appending(path: AgentZedReader.threadsFolder, directoryHint: .isDirectory)
        let brainLogsDir = home.appending(path: ".gemini/antigravity-cli/brain/ag-session/.system_generated/logs", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: threadsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: brainLogsDir, withIntermediateDirectories: true)

        let threadsDB = AgentLogRoot.canonical(threadsDir).appending(path: AgentZedReader.threadsDatabase)
        let transcript = AgentLogRoot.canonical(brainLogsDir).appending(path: "transcript.jsonl")
        FileManager.default.createFile(atPath: threadsDB.path, contents: Data())
        FileManager.default.createFile(atPath: transcript.path, contents: Data())

        let roots = AgentLogRoot.all(home: home).filter { $0.provider == .antigravity }
        suite.expect(roots.count == 4 && roots.filter(\.exists).count == 2,
                     "Antigravity registers its three brain roots and Zed's threads folder")

        let found = AgentLogReader.discover(roots, since: Date().addingTimeInterval(-3600)).map(\.path)
        suite.expect(found.contains(threadsDB.path) && found.contains(transcript.path),
                     "discovery finds threads.db and Antigravity brain transcripts")
        suite.expect(AgentLogReader.isLog(threadsDB.path)
                        && AgentLogReader.isLog(threadsDB.path + "-wal")
                        && AgentLogReader.isLog(transcript.path),
                     "AgentLogReader recognizes Zed database, WAL and transcript paths")
        suite.expect(AgentZedReader.provider(modelProvider: "openai-subscribed", model: "gpt-6.2-sol") == .codex
                        && AgentZedReader.provider(modelProvider: "anthropic", model: "claude-sonnet-4-6") == .claude
                        && AgentZedReader.provider(modelProvider: "google", model: "gemini-2.5-pro") == .antigravity
                        && AgentZedReader.provider(modelProvider: "zed.dev", model: "gemini-helium-high") == .antigravity,
                     "Zed native threads attribute to their real AI provider")
    }

    private static func nativeThreadsAndDeltas(_ suite: TestSuite) {
        let home = tempDir("threads")
        defer { try? FileManager.default.removeItem(at: home) }
        let threadsDir = home.appending(path: AgentZedReader.threadsFolder, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: threadsDir, withIntermediateDirectories: true)
        let dbPath = threadsDir.appending(path: AgentZedReader.threadsDatabase).path

        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let t1 = iso.string(from: now.addingTimeInterval(-30))
        let t2 = iso.string(from: now.addingTimeInterval(-10))
        let t3 = iso.string(from: now)

        let rootThread1: [String: Any] = [
            "model": ["provider": "openai-subscribed", "model": "gpt-6.2-sol"],
            "cumulative_token_usage": ["input_tokens": 1000, "output_tokens": 200, "cache_read_input_tokens": 5000],
            "request_token_usage": ["u1": ["input_tokens": 100, "output_tokens": 20]],
            "messages": [
                ["User": ["id": "u1"]],
                ["Agent": ["tool_results": ["call_1": ["ok": true]]]],
            ],
        ]
        let subagentThread: [String: Any] = [
            "model": ["provider": "openai-subscribed", "model": "gpt-6.2-sol"],
            "subagent_context": ["parent_thread_id": "thread-root"],
            "cumulative_token_usage": ["input_tokens": 300, "output_tokens": 50, "cache_read_input_tokens": 1000],
            "request_token_usage": ["u2": ["input_tokens": 30, "output_tokens": 5]],
            "messages": [
                ["User": ["id": "u2"]],
                ["Agent": ["tool_results": [:] as [String: Any]]],
            ],
        ]

        let rootData1 = try! JSONSerialization.data(withJSONObject: rootThread1)
        let subData = try! JSONSerialization.data(withJSONObject: subagentThread)
        var useZstd = false
        var storedRootData1 = rootData1
        var rootDataType = "json"
        if let zstdPath = AgentZedReader.zstdExecutable(), let compressed = compressZstd(rootData1, zstdPath: zstdPath) {
            storedRootData1 = compressed
            rootDataType = "zstd"
            useZstd = true
        }

        createThreadsDB(at: dbPath, rows: [
            ("thread-root", t1, t1, nil, "/Users/me/Code/OmniWM\n/Users/me/Code/vorssaint-utils", rootDataType, storedRootData1),
            ("thread-sub", t1, t1, "thread-root", "/Users/me/Code/OmniWM", "json", subData),
        ])

        let cursor = AgentLogCursor(path: dbPath, provider: .antigravity)
        let store = AgentUsageStore()
        var seenEntries: [AgentLogEntry] = []

        func readPass() {
            AgentZedReader.readAppended(cursor, since: now.addingTimeInterval(-3600), home: home) { line in
                let entries = ZedReader().parse(line, state: &cursor.state, now: now)
                seenEntries.append(contentsOf: entries)
                let isSubagent = !cursor.state.parentSession.isEmpty
                let turnFile = "\(dbPath)#\(cursor.state.session)"
                let parent = isSubagent ? "\(dbPath)#\(cursor.state.parentSession)" : nil
                store.apply(entries, file: turnFile, provider: cursor.state.zedEntryProvider, tracksTurns: !isSubagent,
                            parent: parent, modified: cursor.modified, now: now)
            }
        }

        readPass()
        suite.expect(store.records.count == 2,
                     "first read records both root and subagent Zed threads (zstd=\(useZstd))")
        let rootRecord = store.records.first { $0.session == "thread-root" }
        suite.expect(rootRecord?.provider == .codex
                        && rootRecord?.model == "gpt-6.2-sol"
                        && rootRecord?.project == "OmniWM"
                        && rootRecord?.tokens == AgentTokens(input: 1000, cacheWrite: 0, cacheRead: 5000, output: 200, reasoning: 0),
                     "OpenAI Zed native thread attributes to Codex with model, project and cumulative tokens")
        suite.expect(store.turns.count == 1 && store.turns.values.first?.id == "\(dbPath)#thread-root"
                        && store.turns.values.first?.provider == .codex,
                     "only the root Zed thread opens a live turn, attributed to Codex")
        suite.expect(store.saved.records.isEmpty && store.saved.turns.isEmpty,
                     "ephemeral threads.db records attributed to Codex still stay out of the archive")

        // Re-reading unchanged database emits nothing new.
        let beforeCount = store.records.count
        seenEntries.removeAll()
        readPass()
        suite.expect(store.records.count == beforeCount && seenEntries.isEmpty,
                     "unchanged Zed threads are skipped without decompressing again")

        // Growing the root thread emits only the token delta and ends the turn when tools clear.
        var rootThread2 = rootThread1
        rootThread2["cumulative_token_usage"] = ["input_tokens": 1400, "output_tokens": 350, "cache_read_input_tokens": 7000]
        rootThread2["messages"] = [
            ["User": ["id": "u1"]],
            ["Agent": ["tool_results": ["call_1": ["ok": true]]]],
            ["Agent": ["tool_results": [:] as [String: Any]]],
        ]
        let rootData2 = try! JSONSerialization.data(withJSONObject: rootThread2)
        upsertThread(at: dbPath, row: ("thread-root", t2, t1, nil, "/Users/me/Code/OmniWM", "json", rootData2))
        readPass()

        let totalRootTokens = store.records.filter { $0.session == "thread-root" }.reduce(0) { $0 + $1.tokens.total }
        suite.expect(totalRootTokens == 1400 + 350 + 7000,
                     "updating a Zed thread emits only the token delta")
        suite.expect(store.turns.isEmpty,
                     "clearing tool_results on the last Agent message ends the live Zed turn")

        // Replacing threads.db emits a reset and re-reads cleanly.
        try? FileManager.default.removeItem(atPath: dbPath)
        createThreadsDB(at: dbPath, rows: [
            ("thread-root", t3, t3, nil, "/Users/me/Code/OmniWM", "json", rootData2),
        ])
        seenEntries.removeAll()
        readPass()
        suite.expect(seenEntries.contains(.reset(now)),
                     "replacing threads.db emits a reset entry")
    }

    private static func antigravitySidebarAndStreaming(_ suite: TestSuite) {
        let home = tempDir("antigravity")
        defer { try? FileManager.default.removeItem(at: home) }
        let stableDir = home.appending(path: AgentZedReader.dbFolder + "/0-stable", directoryHint: .isDirectory)
        let cliLogs = home.appending(path: ".gemini/antigravity-cli/brain/ag-cli-1/.system_generated/logs", directoryHint: .isDirectory)
        let oldLogs = home.appending(path: ".gemini/antigravity-acp/brain/ag-old-1/.system_generated/logs", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: stableDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: cliLogs, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: oldLogs, withIntermediateDirectories: true)

        let now = Date()
        let iso = ISO8601DateFormatter()
        let ts1 = iso.string(from: now.addingTimeInterval(-60))
        let ts2 = iso.string(from: now.addingTimeInterval(-45))
        let ts3 = iso.string(from: now.addingTimeInterval(-30))
        let ts4 = iso.string(from: now.addingTimeInterval(-10))

        let sidebarPath = stableDir.appending(path: AgentZedReader.sidebarDatabase).path
        createSidebarDB(at: sidebarPath, rows: [
            ("antigravity-acp", "ag-cli-1", "/Users/me/Code/OmniWM\n/Users/me/Code/vorssaint-utils", ts1),
            ("antigravity-acp", "ag-old-1", "/Users/me/Code/Project6", ts1),
            ("codex-acp", "codex-123", "/Users/me/Code/OmniWM", ts1),
            (nil, "native-1", "/Users/me/Code/OmniWM", ts1),
        ])

        let cliTranscript = cliLogs.appending(path: "transcript.jsonl")
        let initialCLI = [
            #"{"step_index":0,"type":"USER_INPUT","status":"DONE","created_at":"\#(ts1)"}"#,
            #"{"step_index":1,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\#(ts2)","model":"gemini-helium-high","input_tokens":10000,"cache_read_tokens":0,"output_tokens":300,"tool_calls":[{"name":"run_command"}]}"#,
            #"{"step_index":2,"type":"GENERIC","status":"DONE","created_at":"\#(ts3)"}"#,
        ].joined(separator: "\n") + "\n"
        try! Data(initialCLI.utf8).write(to: cliTranscript)

        let oldTranscript = oldLogs.appending(path: "transcript.jsonl")
        let oldContent = [
            #"{"step_index":0,"type":"USER_INPUT","status":"DONE","created_at":"\#(ts1)"}"#,
            #"{"step_index":1,"type":"RUN_COMMAND","status":"DONE","created_at":"\#(ts2)"}"#,
            #"{"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\#(ts4)","input_tokens":4000,"cache_read_tokens":12000,"output_tokens":500}"#,
        ].joined(separator: "\n") + "\n"
        try! Data(oldContent.utf8).write(to: oldTranscript)

        let cursor = AgentLogCursor(path: sidebarPath, provider: .antigravity)
        let store = AgentUsageStore()
        func readPass() {
            AgentZedReader.readAppended(cursor, since: now.addingTimeInterval(-3600), home: home) { line in
                let entries = ZedReader().parse(line, state: &cursor.state, now: now)
                let turnFile = "\(sidebarPath)#\(cursor.state.session)"
                store.apply(entries, file: turnFile, provider: .antigravity, tracksTurns: true,
                            parent: nil, modified: cursor.modified, now: now)
            }
        }

        readPass()
        let cliRecords = store.records.filter { $0.session == "ag-cli-1" }
        let oldRecords = store.records.filter { $0.session == "ag-old-1" }
        suite.expect(cliRecords.count == 1 && cliRecords[0].model == "gemini-helium-high"
                        && cliRecords[0].project == "OmniWM"
                        && cliRecords[0].tokens == AgentTokens(input: 10000, cacheWrite: 0, cacheRead: 0, output: 300, reasoning: 0),
                     "Antigravity CLI transcript records model, tokens and project from sidebar_threads")
        suite.expect(oldRecords.count == 1 && oldRecords[0].model.isEmpty
                        && oldRecords[0].project == "Project6"
                        && oldRecords[0].tokens == AgentTokens(input: 4000, cacheWrite: 0, cacheRead: 12000, output: 500, reasoning: 0),
                     "older antigravity-acp transcripts without model still record tokens and project")
        suite.expect(!store.records.contains { $0.session == "codex-123" },
                     "codex-acp sessions are never double-counted under Zed")
        suite.expect(store.turns.count == 1 && store.turns.values.first?.id == "\(sidebarPath)#ag-cli-1",
                     "in-progress Antigravity thread stays live while completed one closes")

        // Append the final response (no tool_calls) and verify incremental read + turn completion.
        let handle = try! FileHandle(forWritingTo: cliTranscript)
        try! handle.seekToEnd()
        let appended = #"{"step_index":3,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"\#(ts4)","model":"gemini-helium-high","input_tokens":1500,"cache_read_tokens":9500,"output_tokens":400}"# + "\n"
        try! handle.write(contentsOf: Data(appended.utf8))
        try! handle.close()

        readPass()
        let cliAfter = store.records.filter { $0.session == "ag-cli-1" }
        suite.expect(cliAfter.count == 2 && cliAfter.reduce(0) { $0 + $1.tokens.total } == 10000 + 300 + 1500 + 9500 + 400,
                     "appending to an Antigravity transcript adds only the new step")
        suite.expect(store.turns.isEmpty,
                     "final Antigravity PLANNER_RESPONSE without tool_calls closes the live turn")
    }

    private static func archiveExcludesZed(_ suite: TestSuite) {
        let store = AgentUsageStore()
        let now = Date()
        let zedRecord = AgentUsageRecord(provider: .antigravity, date: now, model: "gemini-helium-high", project: "OmniWM",
                                         session: "s1", tokens: AgentTokens(input: 100, output: 50), cost: nil, savings: 0)
        store.apply([.turnBegan(now), .usage(key: "zed:t1", record: zedRecord, billable: AgentBillable(tokens: zedRecord.tokens))],
                    file: "/tmp/transcript.jsonl#s1", provider: .antigravity, tracksTurns: true, modified: now, now: now)
        suite.expect(store.records.count == 1 && store.turns.count == 1,
                     "Antigravity usage and turns are tracked in memory")
        suite.expect(store.saved.records.isEmpty && store.saved.turns.isEmpty && store.saved.waiting.isEmpty,
                     "Antigravity records and turns stay out of the persisted archive")
        suite.expect(!AgentProvider.antigravity.persistsInArchive && AgentProvider.antigravity.reportsLimits,
                     "Antigravity opts out of archive persistence while enabling limit cards")
    }

    private static func antigravityLimitsParsing(_ suite: TestSuite) {
        let now = Date(timeIntervalSince1970: 1_797_620_000) // ~2026-12-18
        let iso = ISO8601DateFormatter()
        let in3h = iso.string(from: now.addingTimeInterval(3 * 3600))
        let in6d = iso.string(from: now.addingTimeInterval(6 * 86_400))
        let past = iso.string(from: now.addingTimeInterval(-60))

        let singleGroup = Data(#"""
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [{
                "name": "Gemini Models",
                "buckets": [
                  {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.875, "reset_time": "\#(in6d)"},
                  {"id": "gemini-5h", "window": "5h", "remaining_fraction": 0.51, "reset_time": "\#(in3h)"},
                  {"id": "gemini-old", "window": "5h", "remaining_fraction": 0.1, "reset_time": "\#(past)"}
                ]
              }]
            }
          }
        }
        """#.utf8)
        let parsed = AgentAntigravityServer.limits(from: singleGroup, observed: now)
        suite.expect(parsed?.provider == .antigravity && parsed?.source == .account && parsed?.windows.count == 2,
                     "Antigravity usage JSON parses active 5h and weekly buckets and skips expired ones")
        suite.expect(parsed?.windows.first?.id == "antigravity.gemini-5h"
                        && parsed?.windows.first?.kind == .session
                        && parsed?.windows.first?.minutes == 300
                        && parsed?.windows.first?.scope == nil
                        && abs((parsed?.windows.first?.usedPercent ?? 0) - 49.0) < 0.01,
                     "5h bucket sorts first as session window with no redundant scope and usedPercent = 1 - remaining")
        suite.expect(parsed?.windows.last?.id == "antigravity.gemini-weekly"
                        && parsed?.windows.last?.kind == .weekly
                        && parsed?.windows.last?.minutes == 10_080
                        && abs((parsed?.windows.last?.usedPercent ?? 0) - 12.5) < 0.01,
                     "weekly bucket parses as weekly window with accurate percentage")

        let multiGroup = Data(#"""
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {"name": "Gemini", "buckets": [{"id": "g-5h", "window": "5h", "remaining_fraction": 0.6, "reset_time": "\#(in3h)"}]},
                {"name": "Other", "buckets": [{"id": "o-5h", "window": "5h", "remaining_fraction": 0.8, "reset_time": "\#(in3h)"}]}
              ]
            }
          }
        }
        """#.utf8)
        let scoped = AgentAntigravityServer.limits(from: multiGroup, observed: now)
        suite.expect(scoped?.windows.count == 2 && scoped?.windows.allSatisfy { $0.scope != nil } == true,
                     "multi-group Antigravity responses keep group names as window scopes")

        let failed = Data(#"{"status":"ERROR","command":{"data":{"groups":[]}}}"#.utf8)
        suite.expect(AgentAntigravityServer.limits(from: failed, observed: now) == nil,
                     "non-SUCCESS Antigravity responses are ignored")

        if let parsed {
            let after4h = AgentAntigravityServer.current(parsed, now: now.addingTimeInterval(4 * 3600))
            suite.expect(after4h?.windows.count == 1 && after4h?.windows.first?.kind == .weekly,
                         "current() drops expired Antigravity 5h window while keeping active weekly window")
        }
        suite.expect(AgentAntigravityServer.interval(after: nil, pageVisible: true) == AgentAntigravityServer.freshness
                        && AgentAntigravityServer.interval(after: nil, pageVisible: false) == AgentAntigravityServer.backgroundFreshness
                        && AgentAntigravityServer.interval(after: .missing, pageVisible: true) == AgentAntigravityServer.settledRetry,
                     "Antigravity polling intervals match page visibility and failure backoff")
    }

    private static func codexCreditsParsingAndFormatting(_ suite: TestSuite) {
        let now = Date(timeIntervalSince1970: 1_797_620_000)
        let line = Data(#"{"type":"event_msg","timestamp":\#(now.timeIntervalSince1970),"payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":100.0,"window_minutes":300,"resets_at":\#(now.timeIntervalSince1970 + 3600)},"credits":{"has_credits":true,"unlimited":false,"balance":"42759.3585708333"},"plan_type":"plus"}}}"#.utf8)
        var state = AgentLogState()
        let entries = CodexReader().parse(line, state: &state, now: now)
        let limitEntry = entries.compactMap { entry -> AgentLimits? in
            if case .limits(let l) = entry { return l }
            return nil
        }.first
        suite.expect(limitEntry?.credits?.hasCredits == true
                        && limitEntry?.credits?.unlimited == false
                        && abs((limitEntry?.credits?.balance ?? 0) - 42759.3585708333) < 0.001,
                     "CodexReader parses string credits balance from session log rate_limits")

        let serverSnapshot: [String: Any] = [
            "rateLimits": [
                "limitId": "codex",
                "credits": ["hasCredits": true, "unlimited": false, "balance": 12.5],
            ],
        ]
        let serverLimits = AgentCodexServer.limits(serverSnapshot, observed: now)
        suite.expect(serverLimits?.windows.isEmpty == true
                        && serverLimits?.credits?.balance == 12.5,
                     "AgentCodexServer parses credits-only camelCase snapshots even without rate-limit windows")

        let unlimited = AgentLogParser.codexCredits(["credits": ["has_credits": true, "unlimited": true]], observed: now)
        let none = AgentLogParser.codexCredits(["credits": ["has_credits": false, "unlimited": false, "balance": "0"]], observed: now)
        suite.expect(unlimited?.unlimited == true && none == nil,
                     "unlimited credits are preserved while empty credits are omitted")

        let us = Locale(identifier: "en_US")
        if let credits = limitEntry?.credits {
            suite.expect(AgentFormat.credits(credits, locale: us, compact: true) == "42K cr"
                            && AgentFormat.credits(credits, locale: us, compact: false) == "42,759 credits",
                         "AgentFormat.credits formats compact chip and full tooltip strings cleanly")
        }
        if let unlimited {
            suite.expect(AgentFormat.credits(unlimited, locale: us) == "Unlimited",
                         "unlimited credits display as Unlimited")
        }
    }

    private static func pathTraversalRejected(_ suite: TestSuite) {
        let home = tempDir("traversal")
        defer { try? FileManager.default.removeItem(at: home) }
        suite.expect(AgentZedReader.antigravityTranscriptURL(sessionID: "../escape", home: home) == nil
                        && AgentZedReader.antigravityTranscriptURL(sessionID: "a/b", home: home) == nil
                        && AgentZedReader.antigravityTranscriptURL(sessionID: "", home: home) == nil,
                     "antigravity transcript lookup rejects invalid session ids")
    }

    // MARK: SQLite / zstd helpers

    private static func tempDir(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "vorss-zed-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private static func createThreadsDB(at path: String,
                                        rows: [(String, String, String, String?, String, String, Data)]) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        sqlite3_open(path, &db)
        sqlite3_exec(db, """
            CREATE TABLE threads (
                id TEXT PRIMARY KEY,
                summary TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                data_type TEXT NOT NULL,
                data BLOB NOT NULL,
                parent_id TEXT,
                folder_paths TEXT,
                folder_paths_order TEXT,
                created_at TEXT
            );
            """, nil, nil, nil)
        for row in rows { upsertThread(db: db, row: row) }
    }

    private static func upsertThread(at path: String,
                                     row: (String, String, String, String?, String, String, Data)) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        sqlite3_open(path, &db)
        upsertThread(db: db, row: row)
    }

    private static func upsertThread(db: OpaquePointer?,
                                     row: (String, String, String, String?, String, String, Data)) {
        var stmt: OpaquePointer?
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_prepare_v2(db, """
            INSERT OR REPLACE INTO threads (id, summary, updated_at, data_type, data, parent_id, folder_paths, created_at)
            VALUES (?, 'summary', ?, ?, ?, ?, ?, ?);
            """, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, row.0, -1, transient)
        sqlite3_bind_text(stmt, 2, row.1, -1, transient)
        sqlite3_bind_text(stmt, 3, row.5, -1, transient)
        _ = row.6.withUnsafeBytes { bytes in
            sqlite3_bind_blob(stmt, 4, bytes.baseAddress, Int32(bytes.count), transient)
        }
        if let parent = row.3 {
            sqlite3_bind_text(stmt, 5, parent, -1, transient)
        } else {
            sqlite3_bind_null(stmt, 5)
        }
        sqlite3_bind_text(stmt, 6, row.4, -1, transient)
        sqlite3_bind_text(stmt, 7, row.2, -1, transient)
        sqlite3_step(stmt)
    }

    private static func createSidebarDB(at path: String, rows: [(String?, String, String, String)]) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        sqlite3_open(path, &db)
        sqlite3_exec(db, """
            CREATE TABLE sidebar_threads (
                thread_id BLOB PRIMARY KEY,
                session_id TEXT,
                agent_id TEXT,
                title TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                created_at TEXT,
                folder_paths TEXT,
                folder_paths_order TEXT,
                archived INTEGER DEFAULT 0
            );
            """, nil, nil, nil)
        var stmt: OpaquePointer?
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_prepare_v2(db, """
            INSERT INTO sidebar_threads (thread_id, session_id, agent_id, title, updated_at, created_at, folder_paths)
            VALUES (?, ?, ?, 'title', ?, ?, ?);
            """, -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        for (index, row) in rows.enumerated() {
            sqlite3_reset(stmt)
            let tid = Data("t-\(index)".utf8)
            _ = tid.withUnsafeBytes { sqlite3_bind_blob(stmt, 1, $0.baseAddress, Int32($0.count), transient) }
            sqlite3_bind_text(stmt, 2, row.1, -1, transient)
            if let agentID = row.0 {
                sqlite3_bind_text(stmt, 3, agentID, -1, transient)
            } else {
                sqlite3_bind_null(stmt, 3)
            }
            sqlite3_bind_text(stmt, 4, row.3, -1, transient)
            sqlite3_bind_text(stmt, 5, row.3, -1, transient)
            sqlite3_bind_text(stmt, 6, row.2, -1, transient)
            sqlite3_step(stmt)
        }
    }

    private static func compressZstd(_ data: Data, zstdPath: String) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: zstdPath)
        process.arguments = ["-q", "-c"]
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        do { try process.run() } catch { return nil }
        let writer = stdinPipe.fileHandleForWriting
        DispatchQueue.global(qos: .utility).async {
            try? writer.write(contentsOf: data)
            try? writer.close()
        }
        let output = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? output : nil
    }
}
