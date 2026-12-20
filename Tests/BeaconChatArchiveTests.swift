// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum BeaconChatArchiveTests {
    static func run(_ suite: TestSuite) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = directory.appendingPathComponent("quick-chat.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            var archive = try BeaconChatArchive.load(from: url)
            suite.expect(archive.chats.isEmpty && archive.selectedID == nil, "first use has no chat history")
            archive.append(.init(text: "First question", fromUser: true))
            archive.append(.init(text: "First reply", fromUser: false))
            guard let originalID = archive.selectedID else {
                suite.expect(false, "sending the first message selects the chat")
                return
            }
            try archive.save(to: url)
            var reopened = try BeaconChatArchive.load(from: url)
            suite.expect(reopened == archive && reopened.messages.map(\.text) == ["First question", "First reply"],
                         "history keeps the selected transcript and both roles on reopen")
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            suite.expect(attributes[.posixPermissions] as? Int == 0o600, "chat history is readable only by its owner")

            reopened.newChat()
            suite.expect(reopened.messages.isEmpty && reopened.chats.count == 1, "new chat preserves the previous chat")
            reopened.append(.init(text: "", fromUser: true, attachmentNames: ["Screenshot.jpg", "notes.pdf"]))
            suite.expect(reopened.chats.count == 2 && reopened.chats.first?.title == "Screenshot.jpg",
                         "an attachment-only chat uses its first filename as a title")
            try reopened.save(to: url)
            let savedAttachment = try BeaconChatArchive.load(from: url).messages.first
            suite.expect(savedAttachment?.attachmentNames == ["Screenshot.jpg", "notes.pdf"] && savedAttachment?.text == "",
                         "history retains filenames without storing attachment contents")
            suite.expect(savedAttachment?.contextText == "Previous attachments (contents not restored): Screenshot.jpg, notes.pdf",
                         "history replay does not imply attachment contents are available after reopening")
            reopened.select(originalID)
            suite.expect(reopened.messages.map(\.text) == ["First question", "First reply"], "history can reopen an earlier chat")
            reopened.delete(originalID)
            try reopened.save(to: url)
            let afterDeletion = try BeaconChatArchive.load(from: url)
            suite.expect(afterDeletion.selectedID == nil && afterDeletion.chats.count == 1,
                         "deleting the current chat removes it from disk without clearing other history")
        } catch {
            suite.expect(false, "chat archive round trip: \(error)")
        }

        let many = (0..<45).map { BeaconChatArchive.Message(text: "Message \($0)", fromUser: true) }
        suite.expect(BeaconChatArchive.recentContext(many).map(\.id) == many.suffix(40).map(\.id),
                     "context replay keeps recent messages in their original order")
        let large = BeaconChatArchive.Message(text: String(repeating: "é", count: 33_000), fromUser: true)
        suite.expect(BeaconChatArchive.recentContext([large] + Array(many.suffix(1))) == Array(many.suffix(1)),
                     "context replay is bounded in UTF-8 bytes independently of saved history")
    }
}
