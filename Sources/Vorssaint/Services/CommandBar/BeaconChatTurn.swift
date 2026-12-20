// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation
import ImageIO
import UniformTypeIdentifiers

struct BeaconChatImage: Equatable, Sendable {
    let dataURL: String

    fileprivate init?(content: [String: Any]) {
        let maxBytes = 4 * 1024 * 1024
        guard content["type"] as? String == "image", let mimeType = content["mimeType"] as? String,
              let base64 = content["data"] as? String, base64.utf8.count <= ((maxBytes + 2) / 3) * 4 else {
            return nil
        }

        let expectedType: UTType
        switch mimeType {
        case "image/png": expectedType = .png
        case "image/jpeg": expectedType = .jpeg
        case "image/gif": expectedType = .gif
        case "image/webp": expectedType = .webP
        default: return nil
        }

        // Check dimensions before decoding pixels, and keep animated payloads out of the transcript.
        guard let data = Data(base64Encoded: base64), data.count <= maxBytes,
              Self.hasCompleteContainer(data, type: expectedType),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == expectedType.identifier,
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...4096).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...4096).contains(height),
              width * height <= 8 * 1024 * 1024,
              CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }

        dataURL = "data:\(mimeType);base64,\(data.base64EncodedString())"
    }

    // ImageIO may report a complete image even when its container is truncated.
    private static func hasCompleteContainer(_ data: Data, type: UTType) -> Bool {
        switch type {
        case .png:
            return data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
                && data.suffix(12).elementsEqual([0, 0, 0, 0, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82]) // IEND
        case .jpeg:
            return data.starts(with: [0xff, 0xd8, 0xff]) && data.suffix(2).elementsEqual([0xff, 0xd9])
        case .gif:
            return (data.starts(with: "GIF87a".utf8) || data.starts(with: "GIF89a".utf8)) && data.last == 0x3b
        case .webP:
            guard data.count >= 12, data.starts(with: "RIFF".utf8), data[8..<12].elementsEqual("WEBP".utf8) else {
                return false
            }
            let size = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
            return Int(UInt32(littleEndian: size)) == data.count - 8
        default:
            return false
        }
    }
}

/// Accumulates assistant text and validated inline images for this turn.
struct BeaconChatTurn {
    let threadID: String
    let turnID: String
    private var order: [String] = []
    private var messages: [String: String] = [:]
    private var commentary: Set<String> = []
    private var imageItemIDs: Set<String> = []
    private(set) var images: [BeaconChatImage] = []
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
            guard let item = params["item"] as? [String: Any], let id = item["id"] as? String else { return false }
            if method == "item/completed", item["type"] as? String == "mcpToolCall" {
                appendToolImages(from: item, id: id)
                return false // The return value signals text updates; images are consumed separately.
            }
            guard item["type"] as? String == "agentMessage" else { return false }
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

    private mutating func appendToolImages(from item: [String: Any], id: String) {
        let maxImages = 4
        guard images.count < maxImages, !id.isEmpty, !imageItemIDs.contains(id),
              item["status"] as? String == "completed", item["error"] == nil || item["error"] is NSNull,
              let result = item["result"] as? [String: Any],
              result["isError"] == nil || result["isError"] as? Bool == false,
              let content = result["content"] as? [Any] else { return }

        let previousCount = images.count
        var remaining = 8 * 1024 * 1024 - images.reduce(0) { $0 + $1.dataURL.utf8.count }
        for entry in content.prefix(64) {
            guard let entry = entry as? [String: Any], let image = BeaconChatImage(content: entry),
                  image.dataURL.utf8.count <= remaining else { continue }
            remaining -= image.dataURL.utf8.count
            images.append(image)
            if images.count == maxImages { break }
        }
        if images.count > previousCount { imageItemIDs.insert(id) }
    }

    private mutating func set(_ text: String, for id: String) {
        if messages[id] == nil { order.append(id) }
        messages[id] = text
    }
}
