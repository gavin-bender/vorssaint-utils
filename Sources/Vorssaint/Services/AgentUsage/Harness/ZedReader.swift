// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Parses normalized JSON lines produced by `AgentZedReader` for both native
/// Zed agent threads (`threads.db`) and external ACP agent sessions (such as
/// `antigravity-acp`).
struct ZedReader: AgentHarnessReader {
    var provider: AgentProvider { .antigravity }

    func parse(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        guard let json = AgentLogParser.object(line) else { return [] }
        if json["type"] as? String == "reset" {
            state.session = ""
            state.parentSession = ""
            state.zedEntryProvider = .antigravity
            state.zedSessions.removeAll()
            return [.reset(now)]
        }
        guard let kind = json["kind"] as? String,
              let session = json["session"] as? String, !session.isEmpty else { return [] }

        let nativeSession = AgentLogParser.native(session)
        let project = AgentLogParser.native(json["project"] as? String ?? "")
        let parent = AgentLogParser.native(json["parent_session_id"] as? String ?? "")
        state.session = nativeSession
        state.parentSession = parent
        if !project.isEmpty { state.project = project }

        var sessionState = state.zedSessions[nativeSession] ?? ZedSessionState()
        if !project.isEmpty { sessionState.project = project }

        let entries: [AgentLogEntry]
        switch kind {
        case "thread":
            let modelProvider = json["model_provider"] as? String ?? ""
            let model = json["model"] as? String ?? ""
            let resolved = AgentZedReader.provider(modelProvider: modelProvider, model: model)
            state.zedEntryProvider = resolved
            entries = parseNativeThread(json, provider: resolved, session: nativeSession, parent: parent,
                                        sessionState: &sessionState, now: now)
        case "antigravity":
            state.zedEntryProvider = .antigravity
            entries = parseAntigravity(json, session: nativeSession,
                                       sessionState: &sessionState, now: now)
        default:
            entries = []
        }

        if !sessionState.model.isEmpty { state.model = sessionState.model }
        state.zedSessions[nativeSession] = sessionState
        return entries
    }

    private func parseNativeThread(_ json: [String: Any], provider: AgentProvider, session: String, parent: String,
                                   sessionState: inout ZedSessionState, now: Date) -> [AgentLogEntry] {
        let model = AgentLogParser.native(json["model"] as? String ?? "")
        if !model.isEmpty { sessionState.model = model }
        let updatedText = json["updated_at"] as? String ?? ""
        let updated = AgentLogParser.timestamp(updatedText) ?? now
        let working = (json["working"] as? Bool) ?? false
        let requests = AgentLogParser.int(json["requests"])
        let cumulativeTotal = AgentLogParser.int(json["cumulative_total"])
        let tokens = parseTokens(json["tokens"] as? [String: Any])

        var entries: [AgentLogEntry] = []
        if tokens.total > 0 {
            let billable = AgentBillable(tokens: tokens, isAggregate: true)
            let priced = AgentPricing.cost(billable, model: model)
            let key = "zed:thread:\(session):\(updatedText):\(cumulativeTotal)"
            entries.append(.usage(
                key: key,
                record: AgentUsageRecord(
                    provider: provider,
                    date: updated,
                    model: model,
                    project: sessionState.project,
                    session: session,
                    requests: max(1, requests),
                    tokens: tokens,
                    cost: priced.cost,
                    savings: priced.savings
                ),
                billable: billable
            ))
        }

        // Subagents report usage against their parent thread without opening a turn.
        guard parent.isEmpty else { return entries }
        if working {
            if !sessionState.turnOpen {
                sessionState.turnOpen = true
                entries.append(.turnBegan(updated))
            } else {
                entries.append(.turnActive(updated))
            }
            entries.append(.turnContext(model: sessionState.model, project: sessionState.project))
        } else if sessionState.turnOpen {
            sessionState.turnOpen = false
            entries.append(.turnEnded(updated, completed: true, duration: nil))
        }
        return entries
    }

    private func parseAntigravity(_ json: [String: Any], session: String,
                                  sessionState: inout ZedSessionState, now: Date) -> [AgentLogEntry] {
        guard let event = json["event"] as? String else { return [] }
        let date = AgentLogParser.timestamp(json["created_at"]) ?? now

        switch event {
        case "user":
            let wasOpen = sessionState.turnOpen
            sessionState.turnOpen = true
            let entry: AgentLogEntry = wasOpen ? .turnActive(date) : .turnBegan(date)
            return [entry, .turnContext(model: sessionState.model, project: sessionState.project)]

        case "response":
            let model = AgentLogParser.native(json["model"] as? String ?? "")
            if !model.isEmpty { sessionState.model = model }
            let stepIndex = AgentLogParser.int(json["step_index"])
            let tokens = parseTokens(json["tokens"] as? [String: Any])
            let hasToolCalls = (json["has_tool_calls"] as? Bool) ?? false
            let status = (json["status"] as? String ?? "").uppercased()

            var entries: [AgentLogEntry] = []
            if tokens.total > 0 {
                let billable = AgentBillable(tokens: tokens)
                let priced = AgentPricing.cost(billable, model: model)
                let key = "zed:antigravity:\(session):\(stepIndex)"
                entries.append(.usage(
                    key: key,
                    record: AgentUsageRecord(
                        provider: .antigravity,
                        date: date,
                        model: model,
                        project: sessionState.project,
                        session: session,
                        tokens: tokens,
                        cost: priced.cost,
                        savings: priced.savings
                    ),
                    billable: billable
                ))
            }

            if hasToolCalls {
                if !sessionState.turnOpen {
                    sessionState.turnOpen = true
                    entries.append(.turnBegan(date))
                } else {
                    entries.append(.turnActive(date))
                }
                entries.append(.turnContext(model: sessionState.model, project: sessionState.project))
            } else if status == "DONE", sessionState.turnOpen {
                sessionState.turnOpen = false
                entries.append(.turnEnded(date, completed: true, duration: nil))
            } else if sessionState.turnOpen {
                entries.append(.turnActive(date))
            }
            return entries

        case "activity":
            return sessionState.turnOpen ? [.turnActive(date)] : []

        default:
            return []
        }
    }

    private func parseTokens(_ dict: [String: Any]?) -> AgentTokens {
        guard let dict else { return AgentTokens() }
        return AgentTokens(
            input: AgentLogParser.int(dict["input"]),
            cacheWrite: AgentLogParser.int(dict["cache_write"]),
            cacheRead: AgentLogParser.int(dict["cache_read"]),
            output: AgentLogParser.int(dict["output"]),
            reasoning: AgentLogParser.int(dict["reasoning"])
        )
    }
}
