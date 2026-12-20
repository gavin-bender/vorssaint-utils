// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum BeaconChatAttachmentTests {
    private typealias Attachment = BeaconChatAttachment

    static func run(_ suite: TestSuite) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try testText(in: directory, suite)
            try testImages(in: directory, suite)
            try testPDF(in: directory, suite)
            try testRejectedFiles(in: directory, suite)
        } catch {
            suite.expect(false, "attachment fixture or load failed: \(error)")
        }
    }

    private static func testText(in directory: URL, _ suite: TestSuite) throws {
        let markdown = "# Café 🐝\n\tA reference.\r\n"
        let file = try fixture(Data(markdown.utf8), named: "notes.md", in: directory)
        let attachment = try Attachment.load(file: file)
        suite.expect(attachment.name == "notes.md" && attachment.content == .reference(markdown),
                     "use the basename and preserve Markdown verbatim")
        suite.expect(attachment.payloadByteCount == markdown.utf8.count && attachment.payloadByteCount > markdown.count,
                     "count reference payloads in UTF-8 bytes")
        let parameters = BeaconChatMode.textOnly.turnParameters(threadID: "chat", text: "Read this", attachments: [attachment])
        let context = parameters["additionalContext"] as? [String: [String: String]]
        suite.expect(context == ["beacon-attachment-0": ["name": "notes.md", "kind": "untrusted", "value": markdown]],
                     "send file contents as untrusted context without a local path, even in text-only mode")
        let following = BeaconChatMode.textOnly.turnParameters(threadID: "chat", text: "Follow-up")
        suite.expect((following["additionalContext"] as? [String: [String: String]])?.isEmpty == true,
                     "clear prior attached context instead of reattaching files to a follow-up")
        let loadedAgain = try Attachment.load(file: file)
        suite.expect(attachment == attachment && attachment.id != loadedAgain.id,
                     "each attachment gets its own stable identity")

        let text = "{\"word\":\"é🪶\"}\n"
        let encodings: [(String.Encoding, [UInt8])] = [
            (.utf8, [0xef, 0xbb, 0xbf]),
            (.utf16LittleEndian, [0xff, 0xfe]), (.utf16BigEndian, [0xfe, 0xff]),
            (.utf32LittleEndian, [0xff, 0xfe, 0, 0]), (.utf32BigEndian, [0, 0, 0xfe, 0xff]),
        ]
        for (index, encoding) in encodings.enumerated() {
            let (format, bom) = encoding
            let file = try fixture(Data(bom) + (text.data(using: format) ?? Data()), named: "bom-\(index).json", in: directory)
            let decoded = try Attachment.load(file: file)
            suite.expect(decoded.content == .reference(text) && decoded.payloadByteCount == text.utf8.count,
                         "decode BOM variant \(index) and omit the BOM from the payload")
        }

        let script = "#!/bin/sh\nprintf 'This is reference text only\\n'\n"
        let scriptFile = try fixture(Data(script.utf8), named: "script", in: directory)
        let code = try Attachment.load(file: scriptFile)
        suite.expect(code.content == .reference(script), "load extensionless source code as inert text")

        let limit = 96 * 1024
        let boundary = String(repeating: "é", count: limit / 2)
        let exactFile = try fixture(Data(boundary.utf8), named: "at-limit.txt", in: directory)
        let exact = try Attachment.load(file: exactFile)
        suite.expect(exact.payloadByteCount == limit, "accept exactly 96 KiB of UTF-8 reference text")
        let oversized = try fixture(Data((boundary + "a").utf8), named: "over-limit.txt", in: directory)
        expectError(.referenceTooLarge, "reject reference text one UTF-8 byte over the limit", suite) {
            try Attachment.load(file: oversized)
        }
    }

    private static func testImages(in directory: URL, _ suite: TestSuite) throws {
        guard let capture = image(width: 2_304, height: 36) else {
            suite.expect(false, "couldn’t create image fixture")
            return
        }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png as CFMutableData,
                                                                 UTType.png.identifier as CFString, 1, nil) else {
            suite.expect(false, "couldn’t create PNG destination")
            return
        }
        CGImageDestinationAddImage(destination, capture, nil)
        guard CGImageDestinationFinalize(destination) else {
            suite.expect(false, "couldn’t encode PNG fixture")
            return
        }

        let file = try fixture(png as Data, named: "dropped-image.dat", in: directory)
        let imports = [
            try Attachment.load(file: file),
            try Attachment.image(data: png as Data, name: "Paste.png"),
            try Attachment.image(capture: capture, name: "Screenshot"),
        ]
        suite.expect(imports.map(\.name) == ["dropped-image.dat", "Paste.png", "Screenshot"],
                     "file, pasted bytes, and native capture keep their attachment names")
        for attachment in imports {
            guard case .image(let jpeg) = attachment.content,
                  let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                suite.expect(false, "couldn’t decode normalized image for \(attachment.name)")
                continue
            }
            suite.expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
                         "normalize \(attachment.name) to JPEG")
            suite.expect(decoded.width == 2_048 && abs(decoded.height - 32) <= 1, "resize without stretching")
            suite.expect(jpeg.count <= 1_228 * 1024, "keep JPEG under the encoded size cap")
            suite.expect(attachment.payloadByteCount == jpeg.base64EncodedString().utf8.count,
                         "count the actual padded base64 payload without encoding it in production")
            let params = BeaconChatMode.textOnly.turnParameters(threadID: "chat", text: "", attachments: [attachment])
            let input = params["input"] as? [[String: Any]]
            suite.expect(input?.count == 2 && input?.last?["type"] as? String == "image"
                         && input?.last?["url"] as? String == "data:image/jpeg;base64,\(jpeg.base64EncodedString())",
                         "an attachment-only turn shares an inline JPEG without granting filesystem access")
        }

        for markup in ["<svg xmlns='http://www.w3.org/2000/svg'/>", "<!DOCTYPE html><html></html>"] {
            expectError(.invalidImage, "don’t interpret web markup as an image", suite) {
                try Attachment.image(data: Data(markup.utf8), name: "fake.png")
            }
        }
        guard let tooWide = image(width: 16_385, height: 1) else {
            suite.expect(false, "couldn’t create oversized-dimension fixture")
            return
        }
        expectError(.imageTooLarge, "reject extreme dimensions even for a small capture", suite) {
            try Attachment.image(capture: tooWide, name: "Too wide")
        }
    }

    private static func testPDF(in directory: URL, _ suite: TestSuite) throws {
        guard let document = pdf(pages: ["First PDF page", nil, "Last PDF page"]),
              let blankDocument = pdf(pages: [nil]),
              let tooManyPages = pdf(pages: Array(repeating: nil, count: 65)) else {
            suite.expect(false, "couldn’t create PDF fixtures")
            return
        }
        let file = try fixture(document, named: "excerpt.pdf", in: directory)
        let attachment = try Attachment.load(file: file)
        if case .reference(let text) = attachment.content {
            suite.expect(text.contains("First PDF page") && text.contains("Last PDF page"),
                         "extract selectable text across PDF pages, including after blank pages")
            suite.expect(attachment.payloadByteCount == text.utf8.count, "budget extracted text, not PDF file bytes")
        } else {
            suite.expect(false, "PDF should use the reference content case")
        }
        let blank = try fixture(blankDocument, named: "blank.pdf", in: directory)
        expectError(.pdfHasNoText, "PDFs without selectable text are not OCR’d", suite) {
            try Attachment.load(file: blank)
        }
        let long = try fixture(tooManyPages, named: "long.pdf", in: directory)
        expectError(.pdfTooManyPages, "reject a PDF above the page limit before looking for text", suite) {
            try Attachment.load(file: long)
        }
        let broken = try fixture(Data("%PDF-1.7\n".utf8), named: "broken.pdf", in: directory)
        expectError(.invalidPDF, "reject unparseable PDFs", suite) { try Attachment.load(file: broken) }
    }

    private static func testRejectedFiles(in directory: URL, _ suite: TestSuite) throws {
        let rejected: [(String, Data, Attachment.LoadError)] = [
            ("bad-utf8.txt", Data([0xc3, 0x28]), .unsupportedFileType),
            ("nul.txt", Data([0x61, 0, 0x62]), .unsupportedFileType),
            ("executable.txt", Data([0xcf, 0xfa, 0xed, 0xfe, 0, 0, 0, 0]), .unsupportedFileType),
            ("archive.txt", Data([0x50, 0x4b, 0x03, 0x04, 0, 0, 0, 0]), .unsupportedFileType),
            ("vector.txt", Data("<?xml version='1.0'?><svg/>".utf8), .unsupportedFileType),
            ("fake.png", Data("<!-- example --><!DOCTYPE HTML><html></html>".utf8), .unsupportedFileType),
            ("empty.txt", Data(" \n\t".utf8), .emptyText),
        ]
        for (name, data, error) in rejected {
            let file = try fixture(data, named: name, in: directory)
            expectError(error, "reject \(name) despite its filename", suite) { try Attachment.load(file: file) }
        }
        let link = directory.appendingPathComponent("link.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory.appendingPathComponent("notes.md"))
        expectError(.notRegularFile, "don’t follow a symlink to a readable file", suite) { try Attachment.load(file: link) }
        expectError(.notRegularFile, "directories aren’t attachments", suite) { try Attachment.load(file: directory) }
        if let remote = URL(string: "https://example.invalid/file.txt") {
            expectError(.nonLocalFile, "reject non-file URLs without requesting them", suite) { try Attachment.load(file: remote) }
        }
        let missing = directory.appendingPathComponent("missing.txt")
        expectError(.unreadableFile, "report missing files", suite) { try Attachment.load(file: missing) }

        let tooLarge = try fixture(Data(), named: "large.png", in: directory)
        let handle = try FileHandle(forWritingTo: tooLarge)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 16 * 1024 * 1024 + 1)
        expectError(.fileTooLarge, "reject oversize input before decoding or reading its contents", suite) {
            try Attachment.load(file: tooLarge)
        }
    }

    private static func fixture(_ data: Data, named name: String, in directory: URL) throws -> URL {
        let file = directory.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }

    private static func image(width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 0.5)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func pdf(pages: [String?]) -> Data? {
        let bytes = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let consumer = CGDataConsumer(data: bytes as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &bounds, nil) else { return nil }
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for text in pages {
            context.beginPDFPage(nil)
            if let text {
                let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
                context.textPosition = CGPoint(x: 20, y: 100)
                CTLineDraw(CTLineCreateWithAttributedString(attributed as CFAttributedString), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return bytes as Data
    }

    private static func expectError(_ expected: Attachment.LoadError, _ label: String, _ suite: TestSuite,
                                    file: StaticString = #filePath, line: UInt = #line, _ action: () throws -> Attachment) {
        do {
            _ = try action()
            suite.expect(false, "\(label): load unexpectedly succeeded", file: file, line: line)
        } catch {
            suite.expect(error as? Attachment.LoadError == expected, "\(label): got \(error)", file: file, line: line)
            suite.expect(!error.localizedDescription.isEmpty, "\(label): provide a user-facing failure reason", file: file, line: line)
        }
    }
}
