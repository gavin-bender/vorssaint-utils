// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import SQLite3

/// How far reading Zed's databases and external ACP transcripts has got.
/// Held in memory only: each launch reads Zed's local stores again.
struct AgentZedProgress {
    struct ThreadState: Equatable {
        var updatedAt: String
        var dataLength: Int64
        var cumulative: AgentTokens
        var requests: Int
        var parentID: String
    }

    struct ACPFileState {
        var sessionID: String
        var project: String
        var offset: UInt64 = 0
        var identity: UInt64 = 0
        var modified: Date = .distantPast
        var pending = Data()
        var discarding = false
    }

    /// Native Zed threads already read from `threads.db`, by thread id.
    var threads: [String: ThreadState] = [:]
    /// Tracked external ACP transcript files, by full file path.
    var acpFiles: [String: ACPFileState] = [:]
    /// Last seen modification time of each sidebar database, by path.
    var sidebarModified: [String: Date] = [:]
}

/// Reads Zed's native agent threads (`~/Library/Application Support/Zed/threads/threads.db`),
/// Zed's sidebar metadata (`db/0-*/db.sqlite`), and Antigravity `transcript.jsonl` logs
/// under `~/.gemini/{antigravity-cli,antigravity-acp,antigravity}/brain/`.
///
/// Zed is a host rather than an AI provider: native `threads.db` rows are attributed to
/// the underlying provider (`openai*`/`gpt-*` -> `.codex`, `anthropic*`/`claude-*` -> `.claude`,
/// `google*`/`gemini*` -> `.antigravity`), while Antigravity transcripts always belong to
/// `.antigravity`.
///
/// External agents that already keep native session logs read by other providers
/// (`codex-acp`, `claude-acp`, `claude-code-acp`, `opencode`, `copilot`) are not
/// counted again here. Prompts, replies, thinking text and tool output are never retained.
enum AgentZedReader {
    static let threadsFolder = "Library/Application Support/Zed/threads"
    static let dbFolder = "Library/Application Support/Zed/db"
    static let threadsDatabase = "threads.db"
    static let sidebarDatabase = "db.sqlite"

    static let antigravityRoots = [
        ".gemini/antigravity-cli/brain",
        ".gemini/antigravity-acp/brain",
        ".gemini/antigravity/brain",
    ]

    /// True when a record or turn came from Zed's `threads.db`, which is re-read
    /// fresh on each launch rather than persisted in the usage archive.
    static func isEphemeralSource(_ path: String) -> Bool {
        let base = path.split(separator: "#", maxSplits: 1).first.map(String.init) ?? path
        return base == threadsDatabase || base.hasSuffix("/" + threadsDatabase)
    }

    /// Zed's `threads.db` carries native threads for OpenAI, Anthropic and Google
    /// models, so it is read whenever any of those providers is enabled.
    static func readsRoot(_ root: AgentLogRoot, enabled: Set<AgentProvider>) -> Bool {
        if root.provider == .antigravity && root.url.lastPathComponent == "threads" {
            return enabled.contains(.antigravity) || enabled.contains(.codex) || enabled.contains(.claude)
        }
        return enabled.contains(root.provider)
    }

    /// Maps a Zed native thread's `(model.provider, model.model)` to the real AI provider.
    static func provider(modelProvider: String, model: String) -> AgentProvider {
        let mp = modelProvider.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let m = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if mp.contains("anthropic") || m.hasPrefix("claude-") || m.contains("/claude-") {
            return .claude
        }
        if mp.contains("openai") || mp.contains("codex") || mp.contains("chatgpt")
            || m.hasPrefix("gpt-") || m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4")
            || m.contains("codex") {
            return .codex
        }
        if mp.contains("google") || mp.contains("gemini") || mp.contains("antigravity")
            || m.hasPrefix("gemini-") || m.contains("/gemini-") {
            return .antigravity
        }
        if mp.contains("copilot") {
            return .copilot
        }
        return .antigravity
    }

    static func isAntigravityTranscript(_ path: String) -> Bool {
        path.hasSuffix("/.system_generated/logs/transcript.jsonl")
    }

    /// Extracts `<sessionID>` from `.../brain/<sessionID>/.system_generated/logs/transcript.jsonl`.
    static func sessionID(fromTranscriptPath path: String) -> String? {
        let suffix = "/.system_generated/logs/transcript.jsonl"
        guard path.hasSuffix(suffix) else { return nil }
        let trimmed = path.dropLast(suffix.count)
        guard let slash = trimmed.lastIndex(of: "/") else { return nil }
        let id = String(trimmed[trimmed.index(after: slash)...])
        guard !id.isEmpty, !id.contains("..") else { return nil }
        return id
    }

    /// When a Zed database file or its write-ahead log last changed.
    static func fileModified(_ path: String) -> Date? {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        var wal = stat()
        let walModified = stat(path + "-wal", &wal) == 0 ? date(wal.st_mtimespec) : .distantPast
        return max(date(info.st_mtimespec), walModified)
    }

    /// Latest modification time relevant to this Zed cursor: the database itself
    /// (plus WAL), and for a sidebar database cursor, any tracked ACP transcripts.
    static func modified(_ path: String, cursor: AgentLogCursor) -> Date? {
        var latest = fileModified(path)
        for acpPath in cursor.zed.acpFiles.keys {
            var info = stat()
            if stat(acpPath, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG {
                let mtime = date(info.st_mtimespec)
                latest = max(latest ?? mtime, mtime)
            }
        }
        return latest
    }

    static func isThreadsDatabase(_ path: String) -> Bool {
        (path as NSString).lastPathComponent == threadsDatabase
    }

    static func isSidebarDatabase(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        return url.lastPathComponent == sidebarDatabase && url.deletingLastPathComponent().lastPathComponent.hasPrefix("0-")
    }

    static func antigravityTranscriptURL(sessionID: String, home: URL) -> URL? {
        guard !sessionID.isEmpty, !sessionID.contains("/"), !sessionID.contains("..") else { return nil }
        for relative in antigravityRoots {
            let candidate = home.appending(path: relative, directoryHint: .isDirectory)
                .appending(path: sessionID, directoryHint: .isDirectory)
                .appending(path: ".system_generated/logs/transcript.jsonl", directoryHint: .notDirectory)
            var info = stat()
            if stat(candidate.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG {
                return candidate
            }
        }
        return nil
    }

    /// Reads new or changed rows from Zed's `threads.db`, a `db/0-*/db.sqlite`
    /// sidebar database, or an Antigravity `transcript.jsonl` file.
    static func readAppended(_ cursor: AgentLogCursor, since horizon: Date = .distantPast,
                             home: URL = FileManager.default.homeDirectoryForCurrentUser,
                             decompress: (Data) -> Data? = AgentZedReader.decompressZstd,
                             shouldContinue: () -> Bool = { true }, line: (Data) -> Void) {
        guard shouldContinue() else { return }
        if isThreadsDatabase(cursor.path) {
            readThreadsDatabase(cursor, since: horizon, decompress: decompress,
                                shouldContinue: shouldContinue, line: line)
        } else if isSidebarDatabase(cursor.path) {
            readSidebarDatabase(cursor, since: horizon, home: home,
                                shouldContinue: shouldContinue, line: line)
        } else if isAntigravityTranscript(cursor.path),
                  let sessionID = sessionID(fromTranscriptPath: cursor.path) {
            var fileState = cursor.zed.acpFiles[cursor.path]
                ?? AgentZedProgress.ACPFileState(sessionID: sessionID, project: "")
            let project = projectName(forSession: sessionID, home: home)
            if !project.isEmpty { fileState.project = project }
            readAntigravityTranscript(path: cursor.path, state: &fileState, since: horizon,
                                      shouldContinue: shouldContinue, line: line)
            cursor.zed.acpFiles[cursor.path] = fileState
            cursor.offset = fileState.offset
            cursor.identity = fileState.identity
            cursor.modified = fileState.modified
        }
    }

    private static let sidebarCacheLock = NSLock()
    private static var sidebarCache: [String: (modified: Date, projects: [String: String])] = [:]

    /// Looks up a session's project folder name from Zed's `sidebar_threads` when available.
    static func projectName(forSession sessionID: String, home: URL) -> String {
        let dbRoot = home.appending(path: dbFolder, directoryHint: .isDirectory)
        guard let channels = try? FileManager.default.contentsOfDirectory(
            at: dbRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return "" }
        for channel in channels where channel.lastPathComponent.hasPrefix("0-") {
            let dbPath = channel.appending(path: sidebarDatabase).path
            guard let mtime = fileModified(dbPath) else { continue }
            let projects: [String: String] = sidebarCacheLock.withLock {
                if let cached = sidebarCache[dbPath], cached.modified >= mtime {
                    return cached.projects
                }
                var loaded: [String: String] = [:]
                var db: OpaquePointer?
                defer { sqlite3_close(db) }
                if sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK {
                    sqlite3_busy_timeout(db, 1000)
                    if exists(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'sidebar_threads'") {
                        var stmt: OpaquePointer?
                        let query = "SELECT session_id, folder_paths FROM sidebar_threads WHERE session_id IS NOT NULL AND session_id != ''"
                        if sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK {
                            defer { sqlite3_finalize(stmt) }
                            while sqlite3_step(stmt) == SQLITE_ROW {
                                guard let sid = text(stmt, 0), let folders = text(stmt, 1) else { continue }
                                let first = firstLine(folders)
                                if !first.isEmpty { loaded[sid] = AgentLogParser.projectName(first) }
                            }
                        }
                    }
                }
                sidebarCache[dbPath] = (mtime, loaded)
                return loaded
            }
            if let project = projects[sessionID], !project.isEmpty { return project }
        }
        return ""
    }

    // MARK: Native threads.db

    static func readThreadsDatabase(_ cursor: AgentLogCursor, since horizon: Date,
                                    decompress: (Data) -> Data?,
                                    shouldContinue: () -> Bool, line: (Data) -> Void) {
        var info = stat()
        guard stat(cursor.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return }
        let identity = UInt64(info.st_ino)
        if identity != cursor.identity {
            let replaced = cursor.identity != 0
            cursor.identity = identity
            restart(cursor, announce: replaced, line: line)
        }
        cursor.modified = fileModified(cursor.path) ?? date(info.st_mtimespec)

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(cursor.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            return
        }
        sqlite3_busy_timeout(db, 2000)
        guard exists(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'threads'") else { return }

        let hasParentID = exists(db, "SELECT 1 FROM pragma_table_info('threads') WHERE name = 'parent_id'")
        let hasFolderPaths = exists(db, "SELECT 1 FROM pragma_table_info('threads') WHERE name = 'folder_paths'")
        let hasCreatedAt = exists(db, "SELECT 1 FROM pragma_table_info('threads') WHERE name = 'created_at'")

        let parentExpr = hasParentID ? "parent_id" : "NULL"
        let folderExpr = hasFolderPaths ? "folder_paths" : "NULL"
        let createdExpr = hasCreatedAt ? "created_at" : "NULL"

        // First scan only metadata columns so unchanged threads are never decompressed.
        let metaQuery = """
        SELECT id, updated_at, \(createdExpr), \(parentExpr), \(folderExpr), data_type, length(data)
        FROM threads
        ORDER BY updated_at ASC
        """
        var metaStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, metaQuery, -1, &metaStmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(metaStmt) }

        var toRead: [(id: String, updatedAt: String, createdAt: String, parentID: String,
                      folderPaths: String, dataType: String, dataLength: Int64)] = []
        var seen = Set<String>()
        while shouldContinue() && sqlite3_step(metaStmt) == SQLITE_ROW {
            guard let id = text(metaStmt, 0), let updatedAt = text(metaStmt, 1) else { continue }
            seen.insert(id)
            let createdAt = text(metaStmt, 2) ?? ""
            let parentID = text(metaStmt, 3) ?? ""
            let folderPaths = text(metaStmt, 4) ?? ""
            let dataType = text(metaStmt, 5) ?? ""
            let dataLength = sqlite3_column_int64(metaStmt, 6)
            if let date = AgentTimestamp.parse(updatedAt), date < horizon { continue }
            if let known = cursor.zed.threads[id],
               known.updatedAt == updatedAt, known.dataLength == dataLength {
                continue
            }
            toRead.append((id, updatedAt, createdAt, parentID, folderPaths, dataType, dataLength))
        }
        // Drop deleted threads from our in-memory table.
        for id in cursor.zed.threads.keys where !seen.contains(id) {
            cursor.zed.threads[id] = nil
        }

        guard !toRead.isEmpty, shouldContinue() else { return }
        var blobStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT data FROM threads WHERE id = ?", -1, &blobStmt, nil) == SQLITE_OK else {
            return
        }
        defer { sqlite3_finalize(blobStmt) }

        for row in toRead where shouldContinue() {
            autoreleasepool {
                sqlite3_reset(blobStmt)
                sqlite3_bind_text(blobStmt, 1, row.id, -1, transient)
                guard sqlite3_step(blobStmt) == SQLITE_ROW,
                      let raw = blob(blobStmt, 0) else { return }
                let payload: Data?
                switch row.dataType.lowercased() {
                case "zstd":
                    payload = decompress(raw)
                case "json", "":
                    payload = raw
                default:
                    payload = nil
                }
                guard let payload,
                      let json = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else {
                    return
                }
                emitThread(id: row.id, row: row, json: json, cursor: cursor, line: line)
            }
        }
    }

    private static func emitThread(id: String,
                                   row: (id: String, updatedAt: String, createdAt: String, parentID: String,
                                         folderPaths: String, dataType: String, dataLength: Int64),
                                   json: [String: Any], cursor: AgentLogCursor, line: (Data) -> Void) {
        let modelObj = json["model"] as? [String: Any]
        let modelProvider = (modelObj?["provider"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (modelObj?["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var projectPath = firstLine(row.folderPaths)
        if projectPath.isEmpty,
           let snapshot = json["initial_project_snapshot"] as? [String: Any],
           let worktrees = snapshot["worktree_snapshots"] as? [[String: Any]],
           let first = worktrees.first?["worktree_path"] as? String {
            projectPath = first
        }
        let project = projectPath.isEmpty ? "" : AgentLogParser.projectName(projectPath)
        var parentID = row.parentID
        if parentID.isEmpty,
           let subagent = json["subagent_context"] as? [String: Any],
           let pid = subagent["parent_thread_id"] as? String {
            parentID = pid
        }

        let cumulative = parseThreadTokens(json["cumulative_token_usage"] as? [String: Any])
        let messages = json["messages"] as? [[String: Any]] ?? []
        let agentCount = messages.reduce(0) { $0 + ($1["Agent"] != nil ? 1 : 0) }
        let requestCount = max(agentCount, (json["request_token_usage"] as? [String: Any])?.count ?? 0)
        var working = false
        if let last = messages.last {
            if last["User"] != nil || last["Compaction"] != nil {
                working = true
            } else if let agent = last["Agent"] as? [String: Any] {
                if let toolResults = agent["tool_results"] as? [String: Any], !toolResults.isEmpty {
                    working = true
                }
            }
        }

        let previous = cursor.zed.threads[id]
        let deltaTokens: AgentTokens
        let deltaRequests: Int
        if let previous, cumulative.total >= previous.cumulative.total {
            deltaTokens = AgentTokens(
                input: max(0, cumulative.input - previous.cumulative.input),
                cacheWrite: max(0, cumulative.cacheWrite - previous.cumulative.cacheWrite),
                cacheRead: max(0, cumulative.cacheRead - previous.cumulative.cacheRead),
                output: max(0, cumulative.output - previous.cumulative.output),
                reasoning: max(0, cumulative.reasoning - previous.cumulative.reasoning)
            )
            deltaRequests = max(0, requestCount - previous.requests)
        } else {
            deltaTokens = cumulative
            deltaRequests = max(deltaTokens.total > 0 ? 1 : 0, requestCount)
        }
        cursor.zed.threads[id] = AgentZedProgress.ThreadState(
            updatedAt: row.updatedAt,
            dataLength: row.dataLength,
            cumulative: cumulative,
            requests: max(requestCount, previous?.requests ?? 0),
            parentID: parentID
        )

        var event: [String: Any] = [
            "kind": "thread",
            "session": id,
            "parent_session_id": parentID,
            "model_provider": modelProvider,
            "model": model,
            "project": project,
            "updated_at": row.updatedAt,
            "created_at": row.createdAt,
            "working": working,
            "requests": deltaTokens.total > 0 ? max(1, deltaRequests) : 0,
            "cumulative_total": cumulative.total,
            "tokens": [
                "input": deltaTokens.input,
                "cache_write": deltaTokens.cacheWrite,
                "cache_read": deltaTokens.cacheRead,
                "output": deltaTokens.output,
                "reasoning": deltaTokens.reasoning,
            ],
        ]
        if let data = try? JSONSerialization.data(withJSONObject: event) {
            event.removeAll()
            line(data)
        }
    }

    static func parseThreadTokens(_ dict: [String: Any]?) -> AgentTokens {
        guard let dict else { return AgentTokens() }
        return AgentTokens(
            input: AgentLogParser.int(dict["input_tokens"]),
            cacheWrite: AgentLogParser.int(dict["cache_creation_input_tokens"]),
            cacheRead: AgentLogParser.int(dict["cache_read_input_tokens"]),
            output: AgentLogParser.int(dict["output_tokens"]),
            reasoning: AgentLogParser.int(dict["reasoning_tokens"])
        )
    }

    // MARK: Sidebar DB + ACP transcripts (Antigravity)

    static func readSidebarDatabase(_ cursor: AgentLogCursor, since horizon: Date, home: URL,
                                    shouldContinue: () -> Bool, line: (Data) -> Void) {
        var info = stat()
        guard stat(cursor.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return }
        let identity = UInt64(info.st_ino)
        if identity != cursor.identity {
            let replaced = cursor.identity != 0
            cursor.identity = identity
            restart(cursor, announce: replaced, line: line)
        }
        let dbModified = fileModified(cursor.path) ?? date(info.st_mtimespec)
        var latestModified = dbModified

        // Re-query `sidebar_threads` only when the sidebar database itself changed
        // (or on first read). Active ACP transcripts are polled directly below.
        if cursor.zed.sidebarModified[cursor.path].map({ dbModified > $0 }) ?? true {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            if sqlite3_open_v2(cursor.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK {
                sqlite3_busy_timeout(db, 2000)
                if exists(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'sidebar_threads'") {
                    let query = """
                    SELECT agent_id, session_id, folder_paths, updated_at
                    FROM sidebar_threads
                    WHERE agent_id IS NOT NULL AND session_id IS NOT NULL AND session_id != ''
                    """
                    var stmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK {
                        defer { sqlite3_finalize(stmt) }
                        var discoveredPaths = Set<String>()
                        while shouldContinue() && sqlite3_step(stmt) == SQLITE_ROW {
                            guard let agentID = text(stmt, 0), let sessionID = text(stmt, 1) else { continue }
                            let folderPaths = text(stmt, 2) ?? ""
                            let project = {
                                let first = firstLine(folderPaths)
                                return first.isEmpty ? "" : AgentLogParser.projectName(first)
                            }()
                            // Only Antigravity ACP threads are read here; codex-acp, claude-acp,
                            // opencode and copilot already write logs read by their own providers.
                            guard agentID == "antigravity-acp",
                                  let transcript = antigravityTranscriptURL(sessionID: sessionID, home: home) else {
                                continue
                            }
                            let path = transcript.path
                            discoveredPaths.insert(path)
                            if var existing = cursor.zed.acpFiles[path] {
                                if !project.isEmpty { existing.project = project }
                                cursor.zed.acpFiles[path] = existing
                            } else {
                                var fstatInfo = stat()
                                guard stat(path, &fstatInfo) == 0, (fstatInfo.st_mode & S_IFMT) == S_IFREG else {
                                    continue
                                }
                                let mtime = date(fstatInfo.st_mtimespec)
                                // Also check sidebar's updated_at so a recent thread is never skipped.
                                let sidebarDate = text(stmt, 3).flatMap(AgentTimestamp.parse)
                                let newest = max(mtime, sidebarDate ?? mtime)
                                guard newest >= horizon else { continue }
                                cursor.zed.acpFiles[path] = AgentZedProgress.ACPFileState(
                                    sessionID: sessionID,
                                    project: project
                                )
                            }
                        }
                        // Remove entries whose session disappeared from the sidebar.
                        for path in cursor.zed.acpFiles.keys where !discoveredPaths.contains(path) {
                            cursor.zed.acpFiles[path] = nil
                        }
                    }
                }
                cursor.zed.sidebarModified[cursor.path] = dbModified
            }
        }

        // Incrementally read each discovered Antigravity transcript.
        for path in cursor.zed.acpFiles.keys.sorted() where shouldContinue() {
            guard var fileState = cursor.zed.acpFiles[path] else { continue }
            readAntigravityTranscript(path: path, state: &fileState, since: horizon,
                                      shouldContinue: shouldContinue, line: line)
            cursor.zed.acpFiles[path] = fileState
            latestModified = max(latestModified, fileState.modified)
        }
        cursor.modified = latestModified
    }

    private static func readAntigravityTranscript(path: String, state: inout AgentZedProgress.ACPFileState,
                                                  since horizon: Date, shouldContinue: () -> Bool,
                                                  line: (Data) -> Void) {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return }
        let size = UInt64(max(0, info.st_size))
        let identity = UInt64(info.st_ino)
        state.modified = date(info.st_mtimespec)
        if identity != state.identity || size < state.offset {
            state.identity = identity
            state.offset = 0
            state.pending = Data()
            state.discarding = false
        }
        guard size > state.offset, let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: state.offset) } catch { return }
        let chunkSize = AgentLogReader.chunkSize
        let maximumLine = AgentLogReader.maximumLine
        while state.offset < size, shouldContinue() {
            let wanted = Int(min(UInt64(chunkSize), size - state.offset))
            guard let chunk = try? handle.read(upToCount: wanted), !chunk.isEmpty else { break }
            state.offset += UInt64(chunk.count)
            var start = chunk.startIndex
            while let newline = chunk[start...].firstIndex(of: 0x0A) {
                if !state.discarding {
                    let part = chunk[start..<newline]
                    let fullLine = state.pending.isEmpty ? Data(part) : (state.pending + part)
                    state.pending = Data()
                    autoreleasepool {
                        emitAntigravityLine(fullLine, sessionID: state.sessionID,
                                            project: state.project, since: horizon, line: line)
                    }
                } else {
                    state.discarding = false
                    state.pending = Data()
                }
                start = chunk.index(after: newline)
            }
            if start < chunk.endIndex && !state.discarding {
                let tail = chunk[start...]
                if state.pending.count + tail.count > maximumLine {
                    state.pending = Data()
                    state.discarding = true
                } else {
                    state.pending.append(contentsOf: tail)
                }
            }
        }
    }

    private static func emitAntigravityLine(_ raw: Data, sessionID: String, project: String,
                                            since horizon: Date, line: (Data) -> Void) {
        guard !raw.isEmpty,
              let json = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              let type = json["type"] as? String else { return }
        let createdAt = json["created_at"] as? String ?? ""
        let parsedDate = AgentTimestamp.parse(createdAt)
        if let parsedDate, parsedDate < horizon { return }

        var payload: [String: Any] = [
            "kind": "antigravity",
            "session": sessionID,
            "project": project,
            "created_at": createdAt,
        ]
        switch type {
        case "USER_INPUT":
            payload["event"] = "user"
        case "PLANNER_RESPONSE":
            payload["event"] = "response"
            payload["step_index"] = AgentLogParser.int(json["step_index"])
            payload["model"] = (json["model"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            payload["status"] = json["status"] as? String ?? ""
            let toolCalls = json["tool_calls"] as? [Any]
            payload["has_tool_calls"] = !(toolCalls?.isEmpty ?? true)
            payload["tokens"] = [
                "input": AgentLogParser.int(json["input_tokens"]),
                "cache_read": AgentLogParser.int(json["cache_read_tokens"]),
                "cache_write": AgentLogParser.int(json["cache_write_tokens"]),
                "output": AgentLogParser.int(json["output_tokens"]),
                "reasoning": AgentLogParser.int(json["reasoning_tokens"]),
            ]
        default:
            payload["event"] = "activity"
        }
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            line(data)
        }
    }

    // MARK: zstd decompression

    private static let zstdLock = NSLock()
    private static var cachedZstdPath: String??

    static func zstdExecutable() -> String? {
        zstdLock.withLock {
            if let cached = cachedZstdPath { return cached }
            var candidates = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]
            if let envPath = ProcessInfo.processInfo.environment["PATH"] {
                for dir in envPath.split(separator: ":") {
                    candidates.append(String(dir) + "/zstd")
                }
            }
            let found = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
            cachedZstdPath = .some(found)
            return found
        }
    }

    /// Decompresses a zstd payload using the local `zstd` binary when available.
    /// Input is written on a background queue while stdout is drained concurrently
    /// to avoid pipe deadlocks on multi-megabyte thread payloads.
    static func decompressZstd(_ data: Data) -> Data? {
        guard !data.isEmpty, let executable = zstdExecutable() else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-d", "-q", "-c"]
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        do {
            try process.run()
        } catch {
            return nil
        }
        let writer = stdinPipe.fileHandleForWriting
        DispatchQueue.global(qos: .utility).async {
            try? writer.write(contentsOf: data)
            try? writer.close()
        }
        let output = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !output.isEmpty else { return nil }
        return output
    }

    // MARK: Helpers

    private static func restart(_ cursor: AgentLogCursor, announce: Bool, line: (Data) -> Void) {
        cursor.zed = AgentZedProgress()
        cursor.state = AgentLogState()
        if announce {
            line(Data(#"{"type":"reset"}"#.utf8))
        }
    }

    private static func firstLine(_ text: String) -> String {
        for raw in text.split(whereSeparator: \.isNewline) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return ""
    }

    private static func date(_ time: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func text(_ stmt: OpaquePointer?, _ column: Int32) -> String? {
        sqlite3_column_text(stmt, column).map { String(cString: $0) }
    }

    private static func blob(_ stmt: OpaquePointer?, _ column: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(stmt, column) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, column))
        guard count > 0 else { return nil }
        return Data(bytes: bytes, count: count)
    }

    private static func exists(_ db: OpaquePointer?, _ query: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW
    }
}
