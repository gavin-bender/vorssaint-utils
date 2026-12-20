// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

#if BEACON
import SwiftUI

@MainActor
private final class BeaconChatModel: ObservableObject {
    static let shared = BeaconChatModel()

    @Published var draft = ""
    @Published private(set) var archive = BeaconChatArchive()
    @Published private(set) var reply: String?
    @Published private(set) var failure: BeaconChatSession.Failure?
    @Published private(set) var historyWarning: String?
    private let historyURL = PrivateFileStore.containerURL?.appendingPathComponent("quick-chat.json")
    private var session: BeaconChatSession?
    private var historyIsReadable = true

    private init() {
        guard let historyURL else { return }
        do { archive = try BeaconChatArchive.load(from: historyURL) }
        catch {
            historyIsReadable = false
            historyWarning = "Beacon couldn’t read the saved chats. New messages will stay in this session."
        }
    }

    var canSend: Bool { reply == nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func send() {
        guard canSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let history = archive.messages
        draft = ""
        failure = nil
        archive.append(.init(text: text, fromUser: true))
        save()
        reply = ""
        let chat = session ?? BeaconChatSession()
        session = chat
        chat.send(text, history: history, update: { [weak self, weak chat] text in
            guard let self, let chat, self.session === chat else { return }
            self.reply = text
        }, completion: { [weak self, weak chat] result in
            guard let self, let chat, self.session === chat else { return }
            switch result {
            case .success(let text):
                self.archive.append(.init(text: text, fromUser: false))
                self.save()
            case .failure(let error):
                self.session = nil
                self.failure = error
            }
            self.reply = nil
        })
    }

    func stop() {
        session?.cancel()
        session = nil
        reply = nil
    }

    func newChat() {
        leaveChat()
        archive.newChat()
        save()
    }

    func select(_ id: UUID) {
        guard archive.selectedID != id else { return }
        leaveChat()
        archive.select(id)
        save()
    }

    func delete(_ id: UUID) {
        if archive.selectedID == id { leaveChat() }
        archive.delete(id)
        save()
    }

    private func leaveChat() {
        stop()
        failure = nil
        draft = ""
    }

    private func save() {
        // A corrupt or unreadable archive must not be replaced by an empty one.
        guard historyIsReadable, let historyURL else { return }
        do {
            try archive.save(to: historyURL)
            historyWarning = nil
        } catch {
            historyWarning = "Beacon couldn’t save chat history."
        }
    }
}

/// A mode of the existing command bar: the parent owns the glass, the notch
/// inset, the opening animation and the keyboard window.
@MainActor
struct BeaconChatView: View {
    var back: () -> Void
    @ObservedObject private var model = BeaconChatModel.shared
    @FocusState private var composerFocused: Bool
    @State private var showsHistory = false
    @State private var pendingDeletion: UUID?
    private let transcriptEnd = "transcript-end"

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let warning = model.historyWarning {
                Label(warning, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
            }
            if showsHistory {
                history
            } else {
                transcript
                Divider()
                composer
            }
        }
        .onAppear { focusComposer() }
        .onChange(of: showsHistory) { _, shown in
            if !shown { focusComposer() }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: back) {
                Image(systemName: "chevron.left")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to search")
            .help("Back to search (Esc)")
            Label("AI Chat", systemImage: "sparkles")
                .font(.headline)
            Spacer()
            Button {
                pendingDeletion = nil
                showsHistory.toggle()
            } label: {
                Label(showsHistory ? "Current Chat" : "History", systemImage: showsHistory ? "bubble.left" : "clock.arrow.circlepath")
            }
            .buttonStyle(.borderless)
            .disabled(model.archive.chats.isEmpty && !showsHistory)
            Button {
                pendingDeletion = nil
                model.newChat()
                showsHistory = false
                focusComposer()
            } label: {
                Label("New Chat", systemImage: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .disabled(model.archive.selectedID == nil && model.draft.isEmpty && !showsHistory)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder private var transcript: some View {
        if model.archive.messages.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "sparkles").font(.system(size: 28, weight: .medium)).foregroundStyle(.secondary)
                Text("What’s on your mind?").font(.title3.weight(.medium))
                Text("Uses your signed-in Codex account. Your chat history is saved on this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(16)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(model.archive.messages) { message in
                            bubble(message.text, fromUser: message.fromUser)
                        }
                        if let reply = model.reply {
                            if reply.isEmpty {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Waiting for Codex…").foregroundStyle(.secondary)
                                }
                            } else {
                                bubble(reply, fromUser: false)
                            }
                        }
                        if let failure = model.failure {
                            Label(failure.localizedDescription, systemImage: "exclamationmark.circle")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        Color.clear.frame(height: 1).id(transcriptEnd)
                    }
                    .padding(16)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: model.archive.messages.count) { proxy.scrollTo(transcriptEnd, anchor: .bottom) }
            }
            .id(model.archive.selectedID)
        }
    }

    private var history: some View {
        VStack(spacing: 0) {
            if model.archive.chats.isEmpty {
                Text("No saved chats").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.archive.chats) { chat in
                            HStack(spacing: 8) {
                                Button {
                                    model.select(chat.id)
                                    pendingDeletion = nil
                                    showsHistory = false
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: chat.id == model.archive.selectedID ? "bubble.left.fill" : "bubble.left")
                                        Text(verbatim: chat.title).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    pendingDeletion = chat.id
                                } label: {
                                    Image(systemName: "trash").frame(width: 26, height: 24)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("Delete chat")
                                .accessibilityLabel("Delete chat")
                            }
                            .padding(.trailing, 6)
                            .background(.primary.opacity(chat.id == model.archive.selectedID ? 0.09 : 0.03),
                                        in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(12)
                }
            }
            if let id = pendingDeletion {
                Divider()
                HStack {
                    Text("Delete this chat from Beacon?").font(.callout)
                    Spacer()
                    Button("Cancel") { pendingDeletion = nil }
                    Button("Delete", role: .destructive) {
                        model.delete(id)
                        pendingDeletion = nil
                    }
                }
                .padding(12)
            }
        }
    }

    private var composer: some View {
        HStack(spacing: 10) {
            TextField("Ask anything…", text: $model.draft)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($composerFocused)
                .onSubmit { model.send() }
            if model.reply != nil {
                Button(action: model.stop) {
                    Image(systemName: "stop.fill").accessibilityLabel("Stop reply")
                }
                .buttonStyle(.bordered)
            } else {
                Button {
                    model.send()
                    focusComposer()
                } label: {
                    Image(systemName: "arrow.up").accessibilityLabel("Send message")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSend)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func focusComposer() {
        DispatchQueue.main.async { if !showsHistory { composerFocused = true } }
    }

    private func bubble(_ text: String, fromUser: Bool) -> some View {
        Text(verbatim: text)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.primary.opacity(fromUser ? 0.11 : 0.05), in: RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: .infinity, alignment: fromUser ? .trailing : .leading)
            .accessibilityLabel(Text(verbatim: "\(fromUser ? "You" : "Codex"): \(text)"))
    }
}
#endif
