// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

enum BeaconChatTurnTests {
    private static let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQAAAAA3bvkkAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg=="
    private static let gif = "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAkQBADs="
    private static let webP = "UklGRh4AAABXRUJQVlA4TBEAAAAvAAAAAAfQ//73v/+BiOh/AAA="

    static func run(_ suite: TestSuite) {
        testText(suite)
        testImages(suite)
        testInvalidImages(suite)
    }

    private static func testText(_ suite: TestSuite) {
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

    private static func testImages(_ suite: TestSuite) {
        var turn = BeaconChatTurn(threadID: "chat", turnID: "current")
        let item = toolItem("tool", content: [
            ["type": "text", "text": "private tool output"], image(png), 42,
            image(gif, mimeType: "image/gif"), image(webP, mimeType: "image/webp")
        ])
        let completed = event("item/completed", ["item": item])
        _ = turn.receive(event("item/started", ["item": item]))
        _ = turn.receive(event("item/completed", ["item": item], thread: "other"))
        _ = turn.receive(event("item/completed", ["item": item], turn: "previous"))
        suite.expect(turn.images.isEmpty, "only the current thread and turn's item completions may add images")

        _ = turn.receive(event("item/agentMessage/delta", ["itemId": "1", "delta": "Look"]))
        suite.expect(!turn.receive(completed), "image-only events do not signal a text update")
        let expected = ["data:image/png;base64,\(png)", "data:image/gif;base64,\(gif)", "data:image/webp;base64,\(webP)"]
        suite.expect(turn.images.map(\.dataURL) == expected, "retain typed raster images in content order")
        suite.expect(!turn.receive(completed) && turn.images.map(\.dataURL) == expected,
                     "replaying the same completed item does not duplicate its images")
        _ = turn.receive(event("item/agentMessage/delta", ["itemId": "1", "delta": " here"]))
        suite.expect(turn.text == "Look here", "images do not interrupt text streaming or expose tool text or arguments")

        _ = turn.receive(event("turn/completed", ["turn": ["id": "current", "status": "completed"]]))
        let late = toolItem("late", content: [image(png)])
        suite.expect(!turn.receive(event("item/completed", ["item": late])) && turn.images.map(\.dataURL) == expected,
                     "turn completion retains images and rejects late attachments")

        var capped = BeaconChatTurn(threadID: "chat", turnID: "current")
        let many = toolItem("many", content: Array(repeating: image(png), count: 6))
        _ = capped.receive(event("item/completed", ["item": many]))
        suite.expect(capped.images.count == 4, "cap the number of accepted images in a turn")
        _ = capped.receive(event("item/completed", ["item": late]))
        suite.expect(capped.images.count == 4, "the image cap applies across tool results")
    }

    private static func testInvalidImages(_ suite: TestSuite) {
        let truncatedPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQAAAAA3bvkkAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJ"
        let widePNG = "iVBORw0KGgoAAAANSUhEUgAAEAEAAAABAQAAAACZmD3vAAAADklEQVR4nGNgGAUjGwAAAgIAAWWVueUAAAAASUVORK5CYII="
        let animatedGIF = "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAkQBACwAAAAAAQABAAACAkQBADs="
        let invalid: [(String, [String: Any])] = [
            ("invalid base64", image("not base64!")),
            ("base64 text as PNG", image("PGh0bWw+")),
            ("truncated PNG", image(truncatedPNG)),
            ("animated GIF", image(animatedGIF, mimeType: "image/gif")),
            ("mismatched MIME", image(png, mimeType: "image/jpeg")),
            ("SVG", image("PHN2Zy8+", mimeType: "image/svg+xml")),
            ("HTML", image("PGh0bWw+", mimeType: "text/html")),
            ("URL", image("https://example.invalid/picture.png")),
            ("data URL", image("data:image/png;base64,\(png)")),
            ("file reference", ["type": "image", "mimeType": "image/png", "fileId": "file-1"]),
            ("oversized dimensions", image(widePNG)),
            ("oversized base64", image(String(repeating: "A", count: 6 * 1024 * 1024)))
        ]
        for (label, content) in invalid {
            var turn = BeaconChatTurn(threadID: "chat", turnID: "current")
            let item = toolItem(label, content: [content])
            suite.expect(!turn.receive(event("item/completed", ["item": item])) && turn.images.isEmpty,
                         "reject \(label)")
        }

        var turn = BeaconChatTurn(threadID: "chat", turnID: "current")
        let item = toolItem("tool", content: [image(png)])
        let unsuccessful = [
            item.merging(["status": "failed"]) { _, new in new },
            item.merging(["status": "inProgress"]) { _, new in new },
            item.merging(["error": ["message": "failed"]]) { _, new in new },
            item.merging(["result": ["isError": true, "content": [image(png)]]]) { _, new in new },
            ["id": "generated", "type": "imageGeneration", "status": "completed", "result": "/tmp/result.png"]
        ]
        for item in unsuccessful { _ = turn.receive(event("item/completed", ["item": item])) }
        suite.expect(turn.images.isEmpty && turn.text.isEmpty, "ignore unsuccessful results and generated image paths")
        _ = turn.receive(event("item/completed", ["item": item]))
        suite.expect(turn.images.map(\.dataURL) == ["data:image/png;base64,\(png)"],
                     "rejected results do not block a valid completion with the same ID")
    }

    private static func image(_ data: String, mimeType: String = "image/png") -> [String: Any] {
        ["type": "image", "data": data, "mimeType": mimeType]
    }

    private static func toolItem(_ id: String, content: [Any]) -> [String: Any] {
        ["type": "mcpToolCall", "id": id, "status": "completed", "arguments": ["query": "private tool input"],
         "result": ["content": content]]
    }

    private static func event(_ method: String, _ fields: [String: Any], thread: String = "chat", turn: String = "current") -> [String: Any] {
        var params = fields
        params["threadId"] = thread
        params["turnId"] = turn
        return ["method": method, "params": params]
    }
}
