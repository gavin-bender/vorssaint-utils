// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import CoreGraphics
import UniformTypeIdentifiers

@MainActor
enum BeaconChatAttachmentImport {
    enum Source: Sendable {
        case file(URL)
        case image(Data, String)

        nonisolated func load() throws -> BeaconChatAttachment {
            switch self {
            case .file(let url): return try BeaconChatAttachment.load(file: url)
            case .image(let data, let name): return try BeaconChatAttachment.image(data: data, name: name)
            }
        }
    }

    private enum ImportError: LocalizedError {
        case unsupportedItem, unreadableItem, screenRecordingRequired, captureFailed

        var errorDescription: String? {
            switch self {
            case .unsupportedItem: return "Drop a local file or an image to attach it to Beacon."
            case .unreadableItem: return "Beacon couldn’t read the dropped attachment."
            case .screenRecordingRequired: return "Allow screen recording in System Settings, then try again."
            case .captureFailed: return "Beacon couldn’t capture the selected display."
            }
        }
    }

    static func pasteboardInputs(_ pasteboard: NSPasteboard, limit: Int) -> [Source] {
        guard limit > 0 else { return [] }
        var inputs: [Source] = []
        for item in pasteboard.pasteboardItems ?? [] {
            if item.types.contains(.fileURL), let value = item.string(forType: .fileURL),
               let url = URL(string: value), isLocalFileURL(url) {
                inputs.append(.file(url))
            } else {
                for type in item.types {
                    guard let imageType = concreteImageType(type.rawValue),
                          let data = item.data(forType: type), !data.isEmpty else { continue }
                    inputs.append(.image(data, imageName("Pasted Image", type: imageType)))
                    break
                }
            }
            if inputs.count == limit { break }
        }
        return inputs
    }

    static func supports(_ provider: NSItemProvider) -> Bool {
        provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            || provider.registeredTypeIdentifiers.contains { concreteImageType($0) != nil }
    }

    static func attachment(from provider: NSItemProvider) async throws -> BeaconChatAttachment {
        try Task.checkCancellation()
        var firstError: Error?
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            do { return try await fileAttachment(from: provider) }
            catch { firstError = error }
        }
        for identifier in provider.registeredTypeIdentifiers {
            guard let type = concreteImageType(identifier) else { continue }
            try Task.checkCancellation()
            let name = provider.suggestedName ?? imageName("Dropped Image", type: type)
            do { return try await imageAttachment(from: provider, type: type, name: name) }
            catch { firstError = firstError ?? error }
        }
        throw firstError ?? ImportError.unsupportedItem
    }

    static func screenshot(displayID: CGDirectDisplayID,
                           excluding windowIDs: Set<CGWindowID>) async throws -> BeaconChatAttachment {
        try Task.checkCancellation()
        guard CGPreflightScreenCaptureAccess() else {
            Permissions.shared.requestScreenRecording()
            throw ImportError.screenRecordingRequired
        }
        guard let capture = await ScreenshotCaptureEngine.captureDisplay(
            displayID, includePointer: false, hideVorssaintWindows: true, protectedWindowIDs: windowIDs
        ) else { throw ImportError.captureFailed }
        try Task.checkCancellation()
        return try await Task.detached(priority: .userInitiated) {
            try BeaconChatAttachment.image(capture: capture, name: "Screenshot.jpg")
        }.value
    }

    private static func concreteImageType(_ identifier: String) -> UTType? {
        guard let type = UTType(identifier), type != .image, type.conforms(to: .image) else { return nil }
        return type
    }

    private static func imageName(_ base: String, type: UTType) -> String {
        guard let ext = type.preferredFilenameExtension else { return base }
        return "\(base).\(ext)"
    }

    private nonisolated static func isLocalFileURL(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return url.isFileURL && (host.isEmpty || host == "localhost") && url.path.hasPrefix("/")
    }

    private static func fileAttachment(from provider: NSItemProvider) async throws -> BeaconChatAttachment {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { @Sendable item, error in
                guard error == nil else {
                    continuation.resume(throwing: ImportError.unreadableItem)
                    return
                }
                let url: URL?
                if let value = item as? URL {
                    url = value
                } else if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let value = item as? String {
                    url = URL(string: value)
                } else {
                    url = nil
                }
                guard let url, isLocalFileURL(url) else {
                    continuation.resume(throwing: BeaconChatAttachment.LoadError.nonLocalFile)
                    return
                }
                // Read on the provider’s queue while its file URL and access are still valid.
                continuation.resume(with: Result { try Source.file(url).load() })
            }
        }
    }

    private static func imageAttachment(from provider: NSItemProvider, type: UTType,
                                        name: String) async throws -> BeaconChatAttachment {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { @Sendable data, error in
                guard error == nil, let data else {
                    continuation.resume(throwing: ImportError.unreadableItem)
                    return
                }
                continuation.resume(with: Result { try Source.image(data, name).load() })
            }
        }
    }
}
