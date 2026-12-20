// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

enum BeaconChatTurnTests {
    static func run(_ suite: TestSuite) {
        func event(_ method: String, _ fields: [String: Any], thread: String = "chat", turn: String = "current") -> [String: Any] {
            var params = fields
            params["threadId"] = thread
            params["turnId"] = turn
            return ["method": method, "params": params]
        }

        var turn = BeaconChatTurn(threadID: "chat", turnID: "current")
        let delta = "item/agentMessage/delta"
        suite.expect(!turn.receive(event(delta, ["itemId": "old", "delta": "Wrong"], turn: "previous")),
                     "ignore events from an earlier turn")
        suite.expect(!turn.receive(event(delta, ["itemId": "other", "delta": "Wrong"], thread: "other")),
                     "ignore events from another thread")
        _ = turn.receive(event("item/started", ["item": ["type": "agentMessage", "id": "c", "phase": "commentary"]]))
        suite.expect(!turn.receive(event(delta, ["itemId": "c", "delta": "Commentary"])), "hide commentary")
        suite.expect(!turn.receive(event("item/completed", ["item": ["type": "reasoning", "id": "r", "text": "Reasoning"]])),
                     "hide reasoning items")
        suite.expect(turn.receive(event(delta, ["itemId": "1", "delta": "Hello"])) && turn.text == "Hello",
                     "show streamed assistant text")
        suite.expect(turn.receive(event(delta, ["itemId": "1", "delta": " there"])) && turn.text == "Hello there",
                     "append a delta to the same assistant item")
        _ = turn.receive(event("item/completed", ["item": ["type": "agentMessage", "id": "1", "text": "Hello there!"]]))
        suite.expect(turn.text == "Hello there!", "use the completed item without duplicating the stream")
        _ = turn.receive(event("item/completed", ["item": ["type": "agentMessage", "id": "2", "text": "How can I help?"]]))
        suite.expect(turn.text == "Hello there!\n\nHow can I help?", "retain text delivered in multiple items")
        _ = turn.receive(event("turn/completed", ["turn": ["id": "previous", "status": "completed"]]))
        suite.expect(turn.status == nil, "an earlier completion does not end this reply")
        _ = turn.receive(event("turn/completed", ["turn": ["id": "current", "status": "completed"]]))
        suite.expect(turn.status == "completed", "turn completion makes the composer ready for a follow-up")
        suite.expect(!turn.receive(event(delta, ["itemId": "2", "delta": "Late"])), "ignore text after completion")
    }
}
