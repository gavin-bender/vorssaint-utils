// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

#if BEACON
import AppKit

/// One ephemeral Codex thread per panel conversation. The blocking transport and
/// the thread ID belong to this queue; the UI receives replies, status, and approvals.
final class BeaconChatSession {
    enum Failure: LocalizedError {
        case codex(AgentCodexServer.Failure), configuredTools, noReply, incomplete

        var errorDescription: String? {
            switch self {
            case .codex(.missing): return "Install Codex or the Codex CLI to use quick chat."
            case .codex(.needsSignIn): return "Sign in to Codex with ChatGPT, then send a message to reconnect."
            case .codex(.outdated): return "Update Codex to use quick chat."
            case .codex(.unreachable): return "Codex stopped responding. Send another message to reconnect."
            case .codex(.refused), .incomplete: return "Codex couldn’t finish this reply."
            case .configuredTools: return "Beacon couldn’t start quick chat with Codex’s external tools disabled."
            case .noReply: return "Codex didn’t return a text reply."
            }
        }
    }

    struct Reply: Sendable {
        let text: String
        let images: [BeaconChatImage]
    }

    private let mode: BeaconChatMode
    private let queue = DispatchQueue(label: "Beacon.quick-chat", qos: .userInitiated)
    private let cancellation = BoundedProcessCancellation()
    private var connection: AgentCodexConversation?
    private var threadID: String?
    private static let timeout: TimeInterval = 120

    init(mode: BeaconChatMode) { self.mode = mode }

    func send(_ text: String, attachments: [BeaconChatAttachment], history: [BeaconChatArchive.Message], autoApprove: Bool,
              update: @escaping @MainActor (String) -> Void,
              approval: @escaping @MainActor (BeaconChatApproval?) -> Void,
              completion: @escaping @MainActor (Result<Reply, Failure>) -> Void) {
        queue.async {
            guard !self.cancellation.isCancelled else { return }
            let result = self.reply(to: text, attachments: attachments, history: history, autoApprove: autoApprove, update: { reply in
                DispatchQueue.main.async { update(reply) }
            }, approval: { prompt in
                DispatchQueue.main.async { approval(prompt) }
            })
            if case .failure = result { self.disconnect() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func cancel() {
        cancellation.cancel()
        queue.async { self.disconnect() }
    }

    private func disconnect() {
        connection?.end()
        connection = nil
        threadID = nil
    }

    private func connect() -> Result<AgentCodexConversation, Failure> {
        if let connection { return .success(connection) }
        let apps = AgentCodexServer.appIdentifiers.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let executable = AgentCodexServer.executable(apps: apps, home: home,
                                                           searchPath: ProcessInfo.processInfo.environment["PATH"])
        else { return .failure(.codex(.missing)) }
        let options = mode.serverOptions
        let environment = AgentCodexServer.environment(for: executable, searchPath: nil)
        do {
            var server = try open(executable, environment: environment, options: options)
            if !mode.usesTools {
                let externalTools = try Self.enabledMCPServers(on: server)
                if !externalTools.isEmpty {
                    // Codex merges TOML tables, so an empty table does not clear configured servers.
                    disconnect()
                    let disabled = externalTools.flatMap { ["-c", "mcp_servers.\($0).enabled=false"] }
                    server = try open(executable, environment: environment, options: options + disabled)
                    guard try Self.enabledMCPServers(on: server).isEmpty else { throw Failure.configuredTools }
                }
            }
            let account = try server.ask("account/read").mapError(Failure.codex).get()
            if let failure = AgentCodexServer.signInFailure(account) { throw Failure.codex(failure) }
            return .success(server)
        } catch let failure as Failure {
            return .failure(failure)
        } catch {
            return .failure(.codex(.unreachable))
        }
    }

    private func open(_ executable: URL, environment: [String: String], options: [String]) throws -> AgentCodexConversation {
        guard let server = AgentCodexConversation(executable, environment: environment, timeout: Self.timeout,
                                                   cancellation: cancellation, options: options, loadPlugins: mode.usesTools)
        else { throw Failure.codex(.unreachable) }
        connection = server
        try server.start(name: "beacon", title: "Beacon", capabilities: ["experimentalApi": true, "requestAttestation": false])
            .mapError(Failure.codex).get()
        return server
    }

    private static func enabledMCPServers(on server: AgentCodexConversation) throws -> [String] {
        let result = try server.ask("config/read").mapError(Failure.codex).get()
        guard let config = result["config"] as? [String: Any] else { throw Failure.configuredTools }
        guard let entry = config["mcp_servers"], !(entry is NSNull) else { return [] }
        guard let servers = entry as? [String: [String: Any]] else { throw Failure.configuredTools }
        let enabled = servers.keys.filter { servers[$0]?["enabled"] as? Bool != false }.sorted()
        // CLI override paths are split on dots and only support bare server names here.
        guard enabled.allSatisfy({ $0.range(of: #"\A[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil })
        else { throw Failure.configuredTools }
        return enabled
    }

    private func reply(to text: String, attachments: [BeaconChatAttachment], history: [BeaconChatArchive.Message], autoApprove: Bool,
                       update: (String) -> Void, approval: @escaping (BeaconChatApproval?) -> Void) -> Result<Reply, Failure> {
        let server: AgentCodexConversation
        switch connect() {
        case .success(let connection): server = connection
        case .failure(let error): return .failure(error)
        }
        server.renewDeadline(timeout: mode.usesTools ? 300 : Self.timeout)
        if threadID == nil {
            let result = server.ask("thread/start", mode.threadParameters)
            switch result {
            case .failure(let error): return .failure(.codex(error))
            case .success(let value):
                guard let thread = value["thread"] as? [String: Any], thread["ephemeral"] as? Bool == true
                else { return .failure(.codex(.outdated)) }
                guard let id = thread["id"] as? String else { return .failure(.codex(.unreachable)) }
                let items: [[String: Any]] = BeaconChatArchive.recentContext(history).map { message in
                    ["type": "message", "role": message.fromUser ? "user" : "assistant",
                     "content": [["type": message.fromUser ? "input_text" : "output_text", "text": message.contextText]]]
                }
                if !items.isEmpty, case .failure(let error) = server.ask("thread/inject_items", ["threadId": id, "items": items]) {
                    return .failure(.codex(error))
                }
                threadID = id
            }
        }
        guard let threadID else { return .failure(.codex(.unreachable)) }

        var earlyEvents: [[String: Any]] = []
        let result = server.ask("turn/start", mode.turnParameters(threadID: threadID, text: text, attachments: attachments)) { event in
            if earlyEvents.count < 128 { earlyEvents.append(event) }
            else { Self.decline(event, on: server) }
        }
        let turnID: String
        switch result {
        case .failure(let error): return .failure(.codex(error))
        case .success(let value):
            guard let id = (value["turn"] as? [String: Any])?["id"] as? String else {
                return .failure(.codex(.unreachable))
            }
            turnID = id
        }

        var turn = BeaconChatTurn(threadID: threadID, turnID: turnID)
        var nextUpdate = DispatchTime.now()
        var approvals: [BeaconChatApproval] = []
        func receive(_ event: [String: Any]) {
            if event["id"] != nil, event["method"] is String {
                if mode.usesTools, let prompt = BeaconChatApproval(event, threadID: threadID, turnID: turnID, autoApprove: autoApprove) {
                    if let response = prompt.response {
                        _ = server.send(response)
                        return
                    }
                    if approvals.contains(where: { $0.requestID == prompt.requestID }) { return }
                    if approvals.count < 8 {
                        approvals.append(prompt)
                        if approvals.count == 1 { approval(prompt) }
                        return
                    }
                }
                Self.decline(event, on: server)
                return
            }
            if event["method"] as? String == "serverRequest/resolved",
               let params = event["params"] as? [String: Any], params["threadId"] as? String == threadID,
               let id = params["requestId"] as? AnyHashable {
                let wasVisible = approvals.first?.requestID == id
                approvals.removeAll { $0.requestID == id }
                if wasVisible { approval(approvals.first) }
                return
            }
            let changed = turn.receive(event)
            if changed, DispatchTime.now() >= nextUpdate {
                update(turn.text)
                nextUpdate = .now() + .milliseconds(40)
            }
        }
        for event in earlyEvents where turn.status == nil { receive(event) }
        while turn.status == nil {
            guard let event = server.next(poll: {
                guard let response = approvals.first?.response, server.send(response) else { return }
                approvals.removeFirst()
                approval(approvals.first)
            }) else { return .failure(.codex(.unreachable)) }
            receive(event)
        }
        guard turn.status == "completed" else { return .failure(.incomplete) }
        let reply = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return reply.isEmpty && turn.images.isEmpty ? .failure(.noReply) : .success(Reply(text: reply, images: turn.images))
    }

    private static func decline(_ request: [String: Any], on server: AgentCodexConversation) {
        guard request["method"] is String, let id = request["id"] else { return }
        _ = server.send(["id": id, "error": ["code": -32601, "message": "Quick chat does not support this request."]])
    }
}
#endif
