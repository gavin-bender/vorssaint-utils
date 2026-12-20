// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct BeaconChatAttachment: Identifiable, Sendable, Equatable {
    enum Content: Sendable, Equatable {
        case image(Data) // Normalized JPEG, without source metadata.
        case reference(String)
    }

    enum LoadError: LocalizedError, Equatable {
        case nonLocalFile, notRegularFile, notDownloaded, unreadableFile, fileTooLarge, unsupportedFileType
        case emptyText, referenceTooLarge, invalidPDF, pdfTooManyPages, pdfHasNoText
        case invalidImage, imageTooLarge, cannotEncodeImage

        var errorDescription: String? {
            switch self {
            case .nonLocalFile: return "Choose a file on a local drive to attach it."
            case .notRegularFile: return "Choose a regular file, not a folder or a link."
            case .notDownloaded: return "Download this file to your Mac before attaching it."
            case .unreadableFile: return "Beacon couldn’t read the selected file."
            case .fileTooLarge: return "The attachment file exceeds the 16 MiB limit."
            case .unsupportedFileType: return "Choose a raster image, a text file, or a PDF with selectable text."
            case .emptyText: return "This file doesn’t contain any text to attach."
            case .referenceTooLarge: return "The attachment text exceeds 96 KiB. Choose a smaller file or paste an excerpt."
            case .invalidPDF: return "Beacon couldn’t open this PDF. It may be damaged or password-protected."
            case .pdfTooManyPages: return "The PDF has more than 64 pages. Choose a shorter PDF or paste an excerpt."
            case .pdfHasNoText: return "This PDF doesn’t contain selectable text. Scanned PDFs aren’t supported."
            case .invalidImage: return "Beacon couldn’t read this image. Choose a supported raster image."
            case .imageTooLarge: return "The image is too large. Choose a smaller image or crop it before attaching."
            case .cannotEncodeImage: return "Beacon couldn’t convert this image to JPEG."
            }
        }
    }

    let id: UUID
    let name: String
    let content: Content

    /// Counts the base64 or UTF-8 body, not any protocol wrapper around it.
    var payloadByteCount: Int {
        switch content {
        case .image(let jpeg): return ((jpeg.count + 2) / 3) * 4
        case .reference(let text): return text.utf8.count
        }
    }

    private static let maxFileBytes = 16 * 1024 * 1024
    private static let maxReferenceBytes = 96 * 1024
    private static let maxJPEGBytes = 1_228 * 1024
    private static let maxPDFPages = 64
    private static let maxSourceSide = 16_384
    private static let maxSourcePixels = 48 * 1024 * 1024
    private static let maxImageSide = 2_048
    private static let rasterTypes = Set([
        UTType.jpeg, .png, .gif, .tiff, .bmp, .webP, .heic, .heif
    ].map(\.identifier))
    private static let webExtensions: Set<String> = ["html", "htm", "xhtml", "svg", "svgz"]

    private init(name: String, content: Content) {
        id = UUID()
        self.name = name
        self.content = content
    }

    static func load(file: URL) throws -> Self {
        let data = try readLocalFile(file)
        let name = file.lastPathComponent
        let fileExtension = file.pathExtension.lowercased()
        if data.starts(with: "%PDF-".utf8) || fileExtension == "pdf" {
            return Self(name: name, content: .reference(try pdfText(data)))
        }
        if let source = rasterSource(data) {
            return try image(source: source, name: name)
        }
        guard !webExtensions.contains(fileExtension) else { throw LoadError.unsupportedFileType }
        return Self(name: name, content: .reference(try plainText(data)))
    }

    static func image(data: Data, name: String) throws -> Self {
        guard data.count <= maxFileBytes else { throw LoadError.imageTooLarge }
        guard let source = rasterSource(data) else { throw LoadError.invalidImage }
        return try image(source: source, name: name)
    }

    static func image(capture: CGImage, name: String) throws -> Self {
        try validateDimensions(width: capture.width, height: capture.height)
        return Self(name: name, content: .image(try jpeg(from: capture)))
    }

    private static func readLocalFile(_ file: URL) throws -> Data {
        let host = file.host?.lowercased() ?? ""
        guard file.isFileURL, host.isEmpty || host == "localhost" else { throw LoadError.nonLocalFile }
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }

        let descriptor = try file.withUnsafeFileSystemRepresentation { path in
            var info = stat()
            guard let path, lstat(path, &info) == 0 else { throw LoadError.unreadableFile }
            try validateLocalFile(info)
            let fd = Darwin.open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw LoadError.unreadableFile }
            return fd
        }
        defer { _ = Darwin.close(descriptor) }

        // Check the opened descriptor too: the path could change between lstat and open.
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw LoadError.unreadableFile }
        try validateLocalFile(info)
        var volume = statfs()
        guard fstatfs(descriptor, &volume) == 0 else { throw LoadError.unreadableFile }
        guard (volume.f_flags & UInt32(MNT_LOCAL)) != 0 else { throw LoadError.nonLocalFile }
        guard info.st_size <= Int64(maxFileBytes) else { throw LoadError.fileTooLarge }

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        var data = Data()
        while true {
            // The file may grow after fstat. Read at most one byte past the limit.
            let count = min(64 * 1024, maxFileBytes - data.count + 1)
            let chunk: Data?
            do { chunk = try handle.read(upToCount: count) }
            catch { throw LoadError.unreadableFile }
            guard let chunk, !chunk.isEmpty else { return data }
            guard chunk.count <= maxFileBytes - data.count else { throw LoadError.fileTooLarge }
            data.append(chunk)
        }
    }

    private static func validateLocalFile(_ info: stat) throws {
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw LoadError.notRegularFile }
        guard (info.st_flags & UInt32(SF_DATALESS)) == 0 else { throw LoadError.notDownloaded }
    }

    private static func plainText(_ data: Data) throws -> String {
        // Test UTF-32 before UTF-16 because the little-endian BOMs overlap.
        let boms: [([UInt8], String.Encoding)] = [
            ([0xff, 0xfe, 0, 0], .utf32LittleEndian), ([0, 0, 0xfe, 0xff], .utf32BigEndian),
            ([0xef, 0xbb, 0xbf], .utf8), ([0xff, 0xfe], .utf16LittleEndian), ([0xfe, 0xff], .utf16BigEndian),
        ]
        let bom = boms.first { data.starts(with: $0.0) }
        let bytes = data.dropFirst(bom?.0.count ?? 0)
        guard bytes.count <= maxReferenceBytes * 4 else { throw LoadError.referenceTooLarge }
        guard let text = String(data: bytes, encoding: bom?.1 ?? .utf8),
              !text.unicodeScalars.contains(where: { scalar in
                  switch scalar.value {
                  case 9, 10, 12, 13: return false // Tabs, line endings, and form feeds belong in text.
                  case 0...31, 127...159: return true
                  default: return false
                  }
              }) else { throw LoadError.unsupportedFileType }
        guard text.utf8.count <= maxReferenceBytes else { throw LoadError.referenceTooLarge }
        guard hasText(text) else { throw LoadError.emptyText }
        let beginning = text.prefix(1024).trimmingCharacters(in: .whitespacesAndNewlines)
        guard beginning.range(of: #"(?is)^(?:(?:<\?xml\b.*?\?>|<!--.*?-->)\s*)*+(?:<!doctype\s+(?:html|svg)\b|<(?:html|head|body|svg)(?=[\s/>]))"#,
                              options: .regularExpression) == nil else { throw LoadError.unsupportedFileType }
        return text
    }

    private static func pdfText(_ data: Data) throws -> String {
        guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount > 0 else {
            throw LoadError.invalidPDF
        }
        guard document.pageCount <= maxPDFPages else { throw LoadError.pdfTooManyPages }
        var text = ""
        var byteCount = 0
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { throw LoadError.invalidPDF }
            guard let pageText = page.string, hasText(pageText) else { continue }
            let separator = text.isEmpty ? "" : "\n\n"
            let addedBytes = separator.utf8.count + pageText.utf8.count
            guard addedBytes <= maxReferenceBytes - byteCount else { throw LoadError.referenceTooLarge }
            text += separator
            text += pageText
            byteCount += addedBytes
        }
        guard !text.isEmpty else { throw LoadError.pdfHasNoText }
        return text
    }

    private static func hasText(_ text: String) -> Bool {
        text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    private static func rasterSource(_ data: Data) -> CGImageSource? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, rasterTypes.contains(type) else { return nil }
        return source
    }

    private static func image(source: CGImageSource, name: String) throws -> Self {
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard CGImageSourceGetStatus(source) == .statusComplete, index < CGImageSourceGetCount(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw LoadError.invalidImage }
        try validateDimensions(width: width, height: height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxImageSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { throw LoadError.invalidImage }
        return try image(capture: thumbnail, name: name)
    }

    private static func validateDimensions(width: Int, height: Int) throws {
        guard width > 0, height > 0 else { throw LoadError.invalidImage }
        guard width <= maxSourceSide, height <= maxSourceSide, width <= maxSourcePixels / height else {
            throw LoadError.imageTooLarge
        }
    }

    private static func jpeg(from image: CGImage) throws -> Data {
        let scale = min(1, Double(maxImageSide) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw LoadError.cannotEncodeImage
        }
        // Composite transparency onto white and encode pixels without copying source metadata.
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        guard let flattened = context.makeImage() else { throw LoadError.cannotEncodeImage }

        for quality in [0.86, 0.70, 0.52, 0.32] {
            let bytes = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(bytes as CFMutableData,
                                                                     UTType.jpeg.identifier as CFString, 1, nil) else {
                throw LoadError.cannotEncodeImage
            }
            CGImageDestinationAddImage(destination, flattened,
                                       [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw LoadError.cannotEncodeImage }
            if bytes.length <= maxJPEGBytes { return bytes as Data }
        }
        throw LoadError.imageTooLarge
    }
}
