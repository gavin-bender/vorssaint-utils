// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

/// Accumulates only user-facing text for this turn, not tool or reasoning events.
struct BeaconChatTurn {
    let threadID: String
    let turnID: String
    private var order: [String] = []
    private var messages: [String: String] = [:]
    private var commentary: Set<String> = []
    private(set) var status: String?

    init(threadID: String, turnID: String) {
        self.threadID = threadID
        self.turnID = turnID
    }

    var text: String { order.compactMap { messages[$0] }.filter { !$0.isEmpty }.joined(separator: "\n\n") }

    mutating func receive(_ event: [String: Any]) -> Bool {
        guard status == nil, let method = event["method"] as? String, let params = event["params"] as? [String: Any],
              params["threadId"] as? String == threadID else { return false }
        if method == "turn/completed", let turn = params["turn"] as? [String: Any], turn["id"] as? String == turnID {
            status = turn["status"] as? String ?? "failed"
            return false
        }
        guard params["turnId"] as? String == turnID else { return false }
        switch method {
        case "item/agentMessage/delta":
            guard let id = params["itemId"] as? String, let delta = params["delta"] as? String,
                  !commentary.contains(id) else { return false }
            set((messages[id] ?? "") + delta, for: id)
            return true
        case "item/started", "item/completed":
            guard let item = params["item"] as? [String: Any], item["type"] as? String == "agentMessage",
                  let id = item["id"] as? String else { return false }
            if item["phase"] as? String == "commentary" {
                commentary.insert(id)
                return messages.removeValue(forKey: id) != nil
            }
            guard method == "item/completed", !commentary.contains(id), let text = item["text"] as? String else {
                return false
            }
            set(text, for: id)
            return true
        default: return false
        }
    }

    private mutating func set(_ text: String, for id: String) {
        if messages[id] == nil { order.append(id) }
        messages[id] = text
    }
}
