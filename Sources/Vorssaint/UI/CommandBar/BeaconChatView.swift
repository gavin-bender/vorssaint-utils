// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

#if BEACON
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class BeaconChatModel: ObservableObject {
    static let shared = BeaconChatModel()

    @Published var draft = ""
    @Published private(set) var archive = BeaconChatArchive()
    @Published private(set) var reply: String?
    @Published private(set) var approval: BeaconChatApproval?
    @Published private(set) var mode = BeaconChatMode.defaultForChat()
    @Published private(set) var failure: BeaconChatSession.Failure?
    @Published private(set) var historyWarning: String?
    @Published private(set) var attachments: [BeaconChatAttachment] = []
    @Published private(set) var attachmentWarning: String?
    @Published private(set) var isImportingAttachments = false
    private var attachmentImport: Task<Void, Never>?
    private static let attachmentCountLimit = 8
    private static let attachmentByteLimit = 6 * 1024 * 1024
    private let historyURL = PrivateFileStore.containerURL?.appendingPathComponent("quick-chat.json")
    private var session: BeaconChatSession?
    private var historyIsReadable = true
    private var imageReplies: [(id: UUID, images: [BeaconChatImage])] = []
    private var presentation = BeaconChatPresentation()

    private init() {
        guard let historyURL else { return }
        do { archive = try BeaconChatArchive.load(from: historyURL) }
        catch {
            historyIsReadable = false
            historyWarning = "Beacon couldn’t read the saved chats. New messages will stay in this session."
        }
    }

    var canSend: Bool {
        reply == nil && !isImportingAttachments && (!attachments.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func send() {
        guard canSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let history = archive.messages
        let submittedAttachments = attachments
        let names = submittedAttachments.map(\.name)
        draft = ""
        attachments = []
        attachmentWarning = nil
        failure = nil
        archive.append(.init(text: text, fromUser: true, attachmentNames: names.isEmpty ? nil : names))
        save()
        reply = ""
        updateActivity { $0.startTurn() }
        let chat = session ?? BeaconChatSession(mode: mode)
        session = chat
        chat.send(text, attachments: submittedAttachments, history: history, autoApprove: mode == .autoApproveTools,
                  update: { [weak self, weak chat] text in
            guard let self, let chat, self.session === chat else { return }
            self.reply = text
        }, approval: { [weak self, weak chat] prompt in
            guard let self, let chat, self.session === chat else { return }
            self.approval = prompt
            self.updateActivity { $0.setApprovalPending(prompt != nil) }
        }, completion: { [weak self, weak chat] result in
            guard let self, let chat, self.session === chat else { return }
            let shouldReopen: Bool
            switch result {
            case .success(let reply):
                let text = reply.text.isEmpty ? "Image returned by a Codex tool." : reply.text
                let message = BeaconChatArchive.Message(text: text, fromUser: false)
                if !reply.images.isEmpty { self.retain(reply.images, for: message.id) }
                self.archive.append(message)
                self.save()
                shouldReopen = self.updateActivity {
                    $0.completeTurn(succeeded: true, widgetInUse: NotchService.shared.isUsingWidget)
                }
            case .failure(let error):
                self.session = nil
                self.failure = error
                shouldReopen = self.updateActivity { $0.completeTurn(succeeded: false, widgetInUse: false) }
            }
            self.approval = nil
            self.reply = nil
            if shouldReopen { CommandBarService.shared.reopenChatAfterReply() }
        })
    }

    func stop() {
        session?.cancel()
        session = nil
        approval = nil
        reply = nil
        updateActivity { $0.stop() }
    }

    @discardableResult
    func pasteAttachments() -> Bool {
        let sources = BeaconChatAttachmentImport.pasteboardInputs(.general, limit: Self.attachmentCountLimit + 1)
        return importAttachments(count: sources.count) { index in
            let source = sources[index]
            return try await Task.detached(priority: .userInitiated) { try source.load() }.value
        }
    }

    func dropAttachments(_ candidates: [NSItemProvider]) -> Bool {
        let providers = Array(candidates.filter { BeaconChatAttachmentImport.supports($0) }.prefix(Self.attachmentCountLimit + 1))
        return importAttachments(count: providers.count) { index in
            try await BeaconChatAttachmentImport.attachment(from: providers[index])
        }
    }

    func captureScreenshot(on window: NSWindow) {
        guard let displayID = (window.screen ?? NSScreen.withMouse ?? NSScreen.main)?.displayID, displayID != 0 else {
            attachmentWarning = "Beacon couldn’t find a display to capture."
            return
        }
        var excluded: Set<CGWindowID> = []
        if let id = CGWindowID(exactly: window.windowNumber) { excluded.insert(id) }
        importAttachments(count: 1) { _ in
            try await BeaconChatAttachmentImport.screenshot(displayID: displayID, excluding: excluded)
        }
    }

    func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
        attachmentWarning = nil
    }

    func cancelAttachmentImport() {
        attachmentImport?.cancel()
        attachmentImport = nil
        isImportingAttachments = false
        attachmentWarning = nil
    }

    @discardableResult
    private func importAttachments(count: Int, load: @escaping @MainActor (Int) async throws -> BeaconChatAttachment) -> Bool {
        guard count > 0 else { return false }
        guard !isImportingAttachments else {
            attachmentWarning = "Wait for the current attachments to finish loading."
            return true
        }
        let slots = Self.attachmentCountLimit - attachments.count
        let countWarning = "You can attach up to \(Self.attachmentCountLimit) files per message."
        guard slots > 0 else { attachmentWarning = countWarning; return true }
        attachmentWarning = nil
        isImportingAttachments = true
        attachmentImport = Task { [weak self] in
            guard let self else { return }
            var warning: String? = count > slots ? countWarning : nil
            for index in 0..<min(count, slots) {
                do {
                    let attachment = try await load(index)
                    guard !Task.isCancelled else { return }
                    let total = self.attachments.reduce(attachment.payloadByteCount) { $0 + $1.payloadByteCount }
                    if total <= Self.attachmentByteLimit { self.attachments.append(attachment) }
                    else { warning = "Attachments exceed the 6 MiB message limit. Remove a file and try again." }
                } catch {
                    guard !Task.isCancelled else { return }
                    warning = warning ?? error.localizedDescription
                }
            }
            self.attachmentWarning = warning
            self.isImportingAttachments = false
            self.attachmentImport = nil
        }
        return true
    }

    func setPresented(_ presented: Bool) {
        updateActivity { $0.setChatPresented(presented) }
    }

    @discardableResult
    private func updateActivity<Result>(_ update: (inout BeaconChatPresentation) -> Result) -> Result {
        let old = presentation.backgroundActivity
        let result = update(&presentation)
        if old != presentation.backgroundActivity {
            NotchService.shared.setBeaconChatActivity(presentation.backgroundActivity)
        }
        return result
    }

    func setToolMode(_ newMode: BeaconChatMode) {
        guard reply == nil, mode != newMode else { return }
        // Ask and Auto-approve share the same tool-capable thread and its results.
        if mode.usesTools != newMode.usesTools { stop() }
        failure = nil
        mode = newMode
        newMode.rememberAutoApproval()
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
        if let chat = archive.chats.first(where: { $0.id == id }) {
            let messages = Set(chat.messages.map(\.id))
            imageReplies.removeAll { messages.contains($0.id) }
        }
        archive.delete(id)
        save()
    }

    func images(for message: UUID) -> [BeaconChatImage] {
        imageReplies.first { $0.id == message }?.images ?? []
    }

    private func retain(_ images: [BeaconChatImage], for message: UUID) {
        imageReplies.insert((message, images), at: 0)
        var remaining = 16 * 1024 * 1024
        imageReplies = Array(imageReplies.prefix(while: { reply in
            remaining -= reply.images.reduce(0) { $0 + $1.dataURL.utf8.count }
            return remaining >= 0
        }))
    }

    private func leaveChat() {
        stop()
        cancelAttachmentImport()
        attachments = []
        mode = .defaultForChat()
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
    @State private var showsToolOptions = false
    @State private var confirmsAutoApproval = false
    @State private var isDroppingAttachments = false
    @State private var pendingDeletion: UUID?
    private let transcriptEnd = "transcript-end"

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if showsToolOptions && !showsHistory {
                toolOptions
                Divider()
            }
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
                if let approval = model.approval {
                    approvalPanel(approval)
                    Divider()
                }
                if confirmsAutoApproval {
                    autoApprovalConfirmation
                } else {
                    attachmentTray
                    composer
                }
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $isDroppingAttachments) { providers in
            !showsHistory && !confirmsAutoApproval && model.dropAttachments(providers)
        }
        .overlay {
            if isDroppingAttachments && !showsHistory && !confirmsAutoApproval {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
                    .padding(3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onAppear { focusComposer() }
        .onDisappear {
            showsToolOptions = false
            confirmsAutoApproval = false
        }
        .onChange(of: showsHistory) { _, shown in
            showsToolOptions = false
            confirmsAutoApproval = false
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
            if !showsHistory { toolsButton }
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
                showsToolOptions = false
                confirmsAutoApproval = false
                model.newChat()
                showsHistory = false
                focusComposer()
            } label: {
                Label("New Chat", systemImage: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .disabled(model.archive.selectedID == nil && model.draft.isEmpty && model.attachments.isEmpty
                      && !model.isImportingAttachments && !showsHistory)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // Keep these controls in the same window: the Command Bar dismisses clicks outside its panel.
    private var toolsButton: some View {
        Button {
            showsToolOptions.toggle()
            confirmsAutoApproval = false
            if showsToolOptions { composerFocused = false } else { focusComposer() }
        } label: {
            HStack(spacing: 5) {
                switch model.mode {
                case .textOnly: Text("Tools Off")
                case .connectedTools: Text("Tools: Ask")
                case .autoApproveTools: Text("Tools: Auto")
                }
                Image(systemName: showsToolOptions ? "chevron.up" : "chevron.down")
                    .font(.caption2)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityHint(showsToolOptions ? "Hide tool options" : "Show tool options")
        .help("Choose how Beacon handles calls to your connected Codex tools.")
    }

    private var toolOptions: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                toolOption("Off", mode: .textOnly)
                toolOption("Ask for Approval", mode: .connectedTools)
                toolOption("Auto-approve Tool Calls", mode: .autoApproveTools)
            }
            .controlSize(.small)
            .disabled(model.reply != nil)
            if model.reply != nil {
                Text("Wait for the reply or stop it to change tool settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func toolOption(_ title: LocalizedStringKey, mode: BeaconChatMode) -> some View {
        let selected = model.mode == mode
        return Button {
            chooseToolMode(mode)
        } label: {
            if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
        .buttonStyle(.bordered)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chooseToolMode(_ mode: BeaconChatMode) {
        showsToolOptions = false
        if mode == .autoApproveTools, model.mode != mode {
            confirmsAutoApproval = true
        } else {
            model.setToolMode(mode)
            confirmsAutoApproval = false
            focusComposer()
        }
    }

    private var autoApprovalConfirmation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Keep Auto-approve on for all chats?", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text("Connected tools can read, change, or share data without asking. This stays on after restarting Beacon until you choose Off or Ask for Approval.")
                .font(.callout)
            HStack {
                Spacer()
                Button("Cancel") {
                    confirmsAutoApproval = false
                    focusComposer()
                }
                Button("Enable Auto-approve") {
                    model.setToolMode(.autoApproveTools)
                    confirmsAutoApproval = false
                    focusComposer()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var transcript: some View {
        if model.archive.messages.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "sparkles").font(.system(size: 28, weight: .medium)).foregroundStyle(.secondary)
                Text("What’s on your mind?").font(.title3.weight(.medium))
                Text(model.mode.usesTools
                    ? "This chat can use your connected Codex tools to read or change external data."
                    : "Uses your signed-in Codex account. Turn on Tools to use connected apps like Slack or Notion.")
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
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.archive.messages) { message in
                            bubble(message.text, fromUser: message.fromUser, images: model.images(for: message.id),
                                   attachmentNames: message.attachmentNames ?? [])
                        }
                        if let reply = model.reply {
                            if reply.isEmpty {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Waiting for Codex…").foregroundStyle(.secondary)
                                }
                            } else {
                                bubble(reply, fromUser: false, renderRichText: false)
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
                // A fully transparent gap in this non-activating panel can pass wheel events to the app behind it.
                .background(Color.black.opacity(0.01))
                .contentShape(Rectangle())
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

    private func approvalPanel(_ approval: BeaconChatApproval) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Review Codex tool action", systemImage: "exclamationmark.circle")
                .font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: approval.source).fontWeight(.semibold)
                    Text(verbatim: approval.message)
                    if let arguments = approval.arguments {
                        Text(verbatim: arguments).font(.caption.monospaced())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .font(.callout)
            .frame(maxHeight: 120)
            HStack {
                Spacer()
                Button("Decline") { approval.decide(allow: false) }
                Button("Allow Once") { approval.decide(allow: true) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var attachmentTray: some View {
        if !model.attachments.isEmpty || model.isImportingAttachments || model.attachmentWarning != nil {
            VStack(alignment: .leading, spacing: 6) {
                if !model.attachments.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(model.attachments) { attachment in
                                HStack(spacing: 6) {
                                    if case .image(let data) = attachment.content, let preview = NSImage(data: data) {
                                        Image(nsImage: preview).resizable().scaledToFit().frame(width: 30, height: 22)
                                            .accessibilityHidden(true)
                                    } else {
                                        Image(systemName: "doc").accessibilityHidden(true)
                                    }
                                    Text(verbatim: attachment.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 140)
                                    Button { model.removeAttachment(attachment.id) } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(Text("Remove \(attachment.name)"))
                                }
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                                .help(attachment.name)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                if model.isImportingAttachments {
                    HStack {
                        ProgressView().controlSize(.mini)
                        Text("Loading attachments…")
                        Button("Cancel", action: model.cancelAttachmentImport).buttonStyle(.borderless)
                    }
                    .font(.caption)
                }
                if let warning = model.attachmentWarning {
                    Label(warning, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }

    private var composer: some View {
        HStack(spacing: 10) {
            Button(action: CommandBarService.shared.captureChatScreenshot) {
                Image(systemName: "camera.viewfinder").accessibilityLabel("Attach a screenshot")
            }
            .buttonStyle(.borderless)
            .disabled(model.isImportingAttachments)
            .help("Capture this display and attach it (⌘S)")
            TextField("Ask anything…", text: $model.draft)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($composerFocused)
                .onSubmit { model.send() }
                .help("Paste or drop images and files to attach them.")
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

    private func bubble(_ text: String, fromUser: Bool, images: [BeaconChatImage] = [], attachmentNames: [String] = [],
                        renderRichText: Bool = true) -> some View {
        let role = fromUser ? "You" : "Codex"
        return VStack(alignment: .leading, spacing: 6) {
            if renderRichText, let segments = richSegments(in: text, hasImages: !images.isEmpty) {
                BeaconChatRichTextView(text: text, segments: segments, images: images)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(Text(verbatim: role))
            } else if !text.isEmpty {
                Text(verbatim: text)
                    .textSelection(.enabled)
                    .accessibilityLabel(Text(verbatim: "\(role): \(text)"))
            }
            ForEach(attachmentNames.indices, id: \.self) { index in
                Label(attachmentNames[index], systemImage: "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.primary.opacity(fromUser ? 0.11 : 0.05), in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, alignment: fromUser ? .trailing : .leading)
    }

    private func richSegments(in text: String, hasImages: Bool) -> [BeaconChatMath.Segment]? {
        if let math = BeaconChatMath.segments(in: text) { return math }
        // Keep ordinary text bubbles native without spinning up a web view.
        guard hasImages || text.contains("://") || text.localizedCaseInsensitiveContains("www.")
            || text.contains(where: { "[]<>`_*~#|\n".contains($0) })
            || text.hasPrefix("- ") || text.hasPrefix("+ ") || text.first?.isNumber == true else { return nil }
        return [.init(kind: .text, text: text, source: text)]
    }
}
#endif
