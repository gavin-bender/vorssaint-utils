// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The user-visible transcript belongs to Beacon, not the lifetime of a panel
/// or to an ephemeral Codex process. No account data or tool events are saved.
struct BeaconChatArchive: Codable, Equatable {
    struct Message: Codable, Equatable, Identifiable {
        var id = UUID()
        let text: String
        let fromUser: Bool
        var attachmentNames: [String]? = nil

        var contextText: String {
            guard let attachmentNames, !attachmentNames.isEmpty else { return text }
            let note = "Previous attachments (contents not restored): " + attachmentNames.joined(separator: ", ")
            return text.isEmpty ? note : text + "\n\n" + note
        }
    }

    struct Chat: Codable, Equatable, Identifiable {
        let id: UUID
        var messages: [Message]

        var title: String {
            let first = messages.first(where: \.fromUser)
            let text = first?.text ?? ""
            let title = text.isEmpty ? (first?.attachmentNames?.first ?? "Chat") : text
            return String(title.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(72))
        }
    }

    private(set) var chats: [Chat] = []
    private(set) var selectedID: UUID?

    var messages: [Message] { chats.first { $0.id == selectedID }?.messages ?? [] }

    mutating func append(_ message: Message) {
        let id = selectedID ?? UUID()
        var chat = Chat(id: id, messages: [])
        if let index = chats.firstIndex(where: { $0.id == id }) { chat = chats.remove(at: index) }
        chat.messages.append(message)
        chats.insert(chat, at: 0)
        selectedID = id
    }

    mutating func newChat() { selectedID = nil }

    mutating func select(_ id: UUID) {
        if chats.contains(where: { $0.id == id }) { selectedID = id }
    }

    mutating func delete(_ id: UUID) {
        chats.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
    }

    /// Restore recent model context on a new process without truncating what
    /// the person can read in the saved transcript.
    static func recentContext(_ messages: [Message]) -> [Message] {
        var remaining = 64 * 1024
        return Array(messages.suffix(40).reversed().prefix { message in
            remaining -= message.contextText.utf8.count
            return remaining >= 0
        }.reversed())
    }

    static func load(from url: URL) throws -> Self {
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Self() }
    }

    func save(to url: URL) throws {
        let data = try JSONEncoder().encode(self)
        guard PrivateFileStore.createDirectory(at: url.deletingLastPathComponent()),
              PrivateFileStore.write(data, to: url) else { throw CocoaError(.fileWriteUnknown) }
    }
}
