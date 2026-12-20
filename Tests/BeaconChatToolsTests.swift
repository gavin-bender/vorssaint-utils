// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum BeaconChatToolsTests {
    static func run(_ suite: TestSuite) {
        let quick = BeaconChatMode.textOnly
        let connected = BeaconChatMode.connectedTools
        let auto = BeaconChatMode.autoApproveTools
        let domain = "com.vorssaint.tests.beacon-auto-approve.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        func restoredMode() -> BeaconChatMode { .defaultForChat(in: UserDefaults(suiteName: domain)!) }
        suite.expect(restoredMode() == quick, "auto-approve is off until explicitly enabled")
        auto.rememberAutoApproval(in: defaults)
        suite.expect(restoredMode() == auto && defaults.persistentDomain(forName: domain)?[DefaultsKey.beaconChatAutoApprove] as? Bool == true,
                     "auto-approve is saved in the app’s persistent preferences and restored by new readers")
        connected.rememberAutoApproval(in: defaults)
        suite.expect(restoredMode() == quick, "Ask clears persistent auto-approve without making Ask the next chat’s default")
        auto.rememberAutoApproval(in: defaults)
        quick.rememberAutoApproval(in: defaults)
        suite.expect(restoredMode() == quick, "Off clears persistent auto-approve")
        suite.expect(quick.serverOptions.contains("features.apps=false") && quick.serverOptions.contains("web_search=\"disabled\""),
                     "text-only chat still suppresses Codex apps and web search")
        suite.expect(!connected.serverOptions.contains(where: { $0.hasPrefix("features.apps=") || $0.hasPrefix("web_search=") }),
                     "connected chat inherits the user's Codex app and web-search settings")
        suite.expect([quick, connected, auto].allSatisfy {
            $0.serverOptions.contains("features.shell_tool=false") && $0.serverOptions.contains("features.computer_use=false")
                && $0.threadParameters["ephemeral"] as? Bool == true && $0.threadParameters["sandbox"] as? String == "read-only"
        }, "all chat modes keep local execution disabled and Codex threads ephemeral")
        suite.expect((quick.threadParameters["environments"] as? [String])?.isEmpty == true
                     && (quick.turnParameters(threadID: "chat", text: "hello")["environments"] as? [String])?.isEmpty == true,
                     "text-only threads and turns do not select a Codex environment")
        suite.expect(connected.threadParameters["environments"] == nil
                     && connected.turnParameters(threadID: "chat", text: "hello")["environments"] == nil,
                     "connected threads and turns inherit default environments for configured MCP servers")
        let policy = (connected.threadParameters["approvalPolicy"] as? [String: [String: Bool]])?["granular"]
        suite.expect(policy?.filter(\.value).map(\.key) == ["mcp_elicitations"]
                     && connected.threadParameters["approvalsReviewer"] as? String == "user",
                     "connected chat allows only MCP prompts, not local permission escalation")
        suite.expect(auto.usesTools && auto.serverOptions == connected.serverOptions
                     && (auto.threadParameters["approvalPolicy"] as? [String: [String: Bool]])?["granular"] == policy,
                     "auto-approve changes only Beacon’s response to prompts, not the server’s permissions")

        func request(id: Any = "approval-1", thread: String = "chat", turn: Any = "current", mode: String = "form",
                     kind: String = "mcp_tool_call", properties: [String: Any] = [:],
                     method: String = "mcpServer/elicitation/request", markers: [String: Any] = [:]) -> [String: Any] {
            let meta: [String: Any] = ["codex_approval_kind": kind, "connector_name": "Notion", "tool_name": "create_page",
                                       "tool_params": ["title": "Friday"], "persist": "always"]
            let params: [String: Any] = [
                "threadId": thread, "turnId": turn, "mode": mode, "serverName": "codex_apps", "message": "Create page?",
                "requestedSchema": ["type": "object", "properties": properties],
                "_meta": meta.merging(markers) { _, new in new }
            ]
            return ["id": id, "method": method, "params": params]
        }
        func parse(_ request: [String: Any], automatically: Bool = false) -> BeaconChatApproval? {
            BeaconChatApproval(request, threadID: "chat", turnID: "current", autoApprove: automatically)
        }
        let prompt = parse(request())
        suite.expect(prompt?.source == "Notion · create_page" && prompt?.arguments?.contains("Friday") == true,
                     "the person can review the connector, tool and action arguments")
        suite.expect(prompt != nil && prompt?.response == nil, "no response is sent before a user decision")
        prompt?.decide(allow: true)
        prompt?.decide(allow: false)
        let accepted = prompt?.response?["result"] as? [String: Any]
        suite.expect(prompt?.response?["id"] as? String == "approval-1" && accepted?["action"] as? String == "accept"
                     && (accepted?["content"] as? [String: Any])?.isEmpty == true && accepted?["_meta"] is NSNull,
                     "approval echoes the request ID and never remembers permission, even when offered")
        let declinedPrompt = parse(request(id: 7, turn: NSNull()))
        declinedPrompt?.decide(allow: false)
        suite.expect(declinedPrompt?.response?["id"] as? Int == 7
                     && (declinedPrompt?.response?["result"] as? [String: Any])?["action"] as? String == "decline",
                     "declining preserves an integer RPC ID; a nullable turn ID is supported")
        let autoResponse = parse(request(), automatically: true)?.response
        suite.expect(autoResponse?["id"] as? String == "approval-1"
                     && NSDictionary(dictionary: autoResponse?["result"] as? [String: Any] ?? [:]) == NSDictionary(dictionary: accepted ?? [:]),
                     "auto-approve responds immediately with exactly the same one-time approval as the button")
        let large = request(markers: ["tool_params": ["body": String(repeating: "a", count: 33_000)]])
        suite.expect(parse(large) == nil && parse(large, automatically: true)?.response != nil,
                     "only a manual prompt needs to render the potentially long action arguments")
        for marker in ["codex_requires_user_input", "codex_strict_auto_review"] {
            let required = parse(request(markers: [marker: true]), automatically: true)
            suite.expect(required != nil && required?.response == nil, "\(marker) still requires review")
        }
        suite.expect([request(thread: "other"), request(turn: "old"), request(mode: "url"), request(kind: "browser_auth"),
                      request(properties: ["email": ["type": "string"]]), request(method: "item/permissions/requestApproval")]
            .allSatisfy { parse($0) == nil && parse($0, automatically: true) == nil },
                     "stale or unrelated approvals, permission requests, and forms that need data are never approved")

        var chat = BeaconChatPresentation()
        chat.setChatPresented(true)
        chat.startTurn()
        suite.expect(chat.backgroundActivity == nil, "a foreground reply does not show a second activity")
        chat.setChatPresented(false)
        suite.expect(chat.backgroundActivity == .working, "tabbing away reveals a working turn without stopping it")
        chat.setApprovalPending(true)
        suite.expect(chat.backgroundActivity == .needsApproval, "pending approval is visible in the background")
        chat.setChatPresented(true)
        chat.setApprovalPending(false)
        suite.expect(chat.backgroundActivity == nil, "reopening the chat hides activity while keeping the turn")
        chat.setChatPresented(false)
        let reopens = chat.completeTurn(succeeded: true, widgetInUse: false)
        suite.expect(reopens && chat.backgroundActivity == .unread, "idle completion requests reopening and stays unread until shown")
        suite.expect(!chat.completeTurn(succeeded: true, widgetInUse: false), "a duplicate completion does not open the chat again")
        chat.setChatPresented(true)
        chat.setChatPresented(false)
        suite.expect(chat.backgroundActivity == nil, "opening the full chat clears its unread status")
        chat.startTurn()
        let interruptsWidget = chat.completeTurn(succeeded: true, widgetInUse: true)
        suite.expect(!interruptsWidget && chat.backgroundActivity == .unread, "an active widget keeps focus while the reply becomes unread")
        chat.startTurn()
        let opensOnFailure = chat.completeTurn(succeeded: false, widgetInUse: false)
        suite.expect(!opensOnFailure && chat.backgroundActivity == .failed, "background failures are marked without opening the chat")
        chat.stop()
        let opensOnStop = chat.completeTurn(succeeded: true, widgetInUse: false)
        suite.expect(!opensOnStop && chat.backgroundActivity == nil, "stopped turns cannot trigger a stale reopening")
        chat.setChatPresented(true)
        chat.startTurn()
        let reopensForeground = chat.completeTurn(succeeded: true, widgetInUse: false)
        chat.setChatPresented(false)
        suite.expect(!reopensForeground && chat.backgroundActivity == nil, "a reply finished in the foreground is not announced later")

        let modules: [NotchModule] = [.music, .calendar]
        let destinations = NotchSupport.sectionDestinations(modules, query: "", includeChat: true, title: \.rawValue)
        suite.expect(destinations == [.module(.music), .module(.calendar), .chat], "AI Chat does not reorder or replace widgets")
        suite.expect(NotchSupport.sectionDestinations(modules, query: "  CoDeX  ", includeChat: true, title: \.rawValue) == [.chat],
                     "the regular picker search finds AI Chat by its provider")
        suite.expect(NotchSupport.sectionDestinations(modules, query: "music", includeChat: true, title: \.rawValue) == [.module(.music)],
                     "search still finds widgets without forcing in a chat tile")
        suite.expect(NotchSupport.sectionDestinations(modules, query: "", includeChat: false, title: \.rawValue) == [.module(.music), .module(.calendar)],
                     "builds or configurations without chat keep the original picker")
        suite.expect(NotchSupport.adjacentItem(to: .module(.calendar), in: destinations, backwards: false) == .chat
                     && NotchSupport.adjacentItem(to: .chat, in: destinations, backwards: false) == .module(.music),
                     "keyboard traversal includes the chat tile and wraps normally")
    }
}
