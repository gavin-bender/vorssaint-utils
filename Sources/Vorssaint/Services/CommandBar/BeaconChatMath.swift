// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

enum BeaconChatMath {
    struct Segment: Equatable {
        enum Kind: String { case text, inline, display }

        let kind: Kind
        let text: String
        let source: String
    }

    static func segments(in text: String) -> [Segment]? {
        guard text.contains("$") || text.contains("\\") else { return nil }

        var result: [Segment] = []
        var plainStart = text.startIndex
        var scanStart = text.startIndex

        func appendPlain(upTo end: String.Index) {
            guard plainStart < end else { return }
            let plain = String(text[plainStart..<end])
            result.append(Segment(kind: .text, text: plain, source: plain))
        }

        func scan(upTo end: String.Index) {
            for candidate in mathCandidates(in: scanStart..<end, of: text) {
                guard let closing = candidate.closing, candidate.opening.lowerBound >= plainStart else { continue }
                let body = text[candidate.opening.upperBound..<closing.lowerBound]
                guard body.contains(where: { !$0.isWhitespace }) else { continue }
                appendPlain(upTo: candidate.opening.lowerBound)
                let source = String(text[candidate.opening.lowerBound..<closing.upperBound])
                result.append(Segment(kind: candidate.kind, text: String(body), source: source))
                plainStart = closing.upperBound
            }
        }

        for code in codeRanges(in: text) {
            scan(upTo: code.lowerBound)
            scanStart = code.upperBound
        }
        scan(upTo: text.endIndex)
        guard !result.isEmpty else { return nil }
        appendPlain(upTo: text.endIndex)
        return result
    }

    private enum Delimiter {
        case paren, bracket, dollar, doubleDollar

        var kind: Segment.Kind {
            switch self {
            case .paren, .dollar: .inline
            case .bracket, .doubleDollar: .display
            }
        }
    }

    private struct Candidate {
        let kind: Segment.Kind
        let opening: Range<String.Index>
        var closing: Range<String.Index>?
    }

    private static func mathCandidates(in range: Range<String.Index>, of text: String) -> [Candidate] {
        var candidates: [Candidate] = []
        var pending: [Delimiter: Int] = [:]

        // Track only the nearest opener per kind. Keep completed candidates in opening order
        // so an unfinished one never prevents a later, complete formula from being selected.
        func open(_ delimiter: Delimiter, _ marker: Range<String.Index>) {
            pending[delimiter] = candidates.count
            candidates.append(Candidate(kind: delimiter.kind, opening: marker))
        }

        func close(_ delimiter: Delimiter, _ marker: Range<String.Index>, allowed: Bool = true) {
            if let index = pending.removeValue(forKey: delimiter), allowed {
                candidates[index].closing = marker
            }
        }

        var cursor = range.lowerBound
        while cursor < range.upperBound {
            let start = cursor
            let character = text[cursor]
            text.formIndex(after: &cursor)
            switch character {
            case "\\":
                guard cursor < range.upperBound else { continue }
                let next = text[cursor]
                switch next {
                case "\\", "(", ")", "[", "]":
                    text.formIndex(after: &cursor)
                    let marker = start..<cursor
                    switch next {
                    case "(": open(.paren, marker)
                    case ")": close(.paren, marker)
                    case "[": open(.bracket, marker)
                    case "]": close(.bracket, marker)
                    default: break
                    }
                case "$":
                    cursor = run(of: "$", in: text, from: cursor, to: range.upperBound).end
                default: break
                }
            case "$":
                let dollars = run(of: "$", in: text, from: start, to: range.upperBound)
                cursor = dollars.end
                let marker = start..<cursor
                if dollars.width == 1 {
                    // Markdown-style flanking: `$5 and $10` is not math, but `$2x$` is.
                    // Do not search past a rejected dollar for a more distant closer.
                    let tightLeft = start > range.lowerBound && !text[text.index(before: start)].isWhitespace
                    let followedByDigit = cursor < range.upperBound && text[cursor].isASCII && text[cursor].isNumber
                    close(.dollar, marker, allowed: tightLeft && !followedByDigit)
                    if cursor < range.upperBound && !text[cursor].isWhitespace { open(.dollar, marker) }
                } else {
                    pending[.dollar] = nil
                    if dollars.width == 2 {
                        close(.doubleDollar, marker)
                        open(.doubleDollar, marker)
                    }
                }
            default:
                if character.isNewline {
                    pending[.paren] = nil
                    pending[.dollar] = nil
                }
            }
        }
        return candidates
    }

    private struct Backticks {
        let range: Range<String.Index>
        let width: Int
        let escaped: Bool
        var closing: Int?
    }

    private struct Fence {
        let marker: Character
        let width: Int
        let start: String.Index
    }

    private static func codeRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var ticks: [Backticks] = []
        var fence: Fence?

        func finishCodeSpans() {
            // Prelink equal-width runs, so even many distinct unmatched widths cost one pass.
            var nextByWidth: [Int: Int] = [:]
            for index in ticks.indices.reversed() {
                let openingWidth = ticks[index].width - (ticks[index].escaped ? 1 : 0)
                ticks[index].closing = nextByWidth[openingWidth]
                nextByWidth[ticks[index].width] = index
            }
            var index = 0
            while index < ticks.count {
                if let closing = ticks[index].closing {
                    let start = ticks[index].range.lowerBound
                    let opening = ticks[index].escaped ? text.index(after: start) : start
                    ranges.append(opening..<ticks[closing].range.upperBound)
                    index = closing + 1
                } else {
                    index += 1
                }
            }
            ticks.removeAll(keepingCapacity: true)
        }

        var start = text.startIndex
        while start < text.endIndex {
            let end = text[start...].firstIndex(where: \.isNewline) ?? text.endIndex
            let nextLine = end < text.endIndex ? text.index(after: end) : end
            let line = start..<end
            let marker = fenceRun(in: line, of: text)
            if let active = fence {
                if let marker, marker.character == active.marker, marker.width >= active.width,
                   text[marker.end..<end].allSatisfy({ $0 == " " || $0 == "\t" }) {
                    ranges.append(active.start..<nextLine)
                    fence = nil
                }
            } else if let marker, marker.character == "~" || !text[marker.end..<end].contains("`") {
                finishCodeSpans()
                fence = Fence(marker: marker.character, width: marker.width, start: start)
            } else if text[line].allSatisfy(\.isWhitespace) {
                finishCodeSpans()
            } else {
                var cursor = start
                var escaped = false
                while cursor < end {
                    let character = text[cursor]
                    if character == "`" {
                        let marker = run(of: "`", in: text, from: cursor, to: end)
                        ticks.append(Backticks(range: cursor..<marker.end, width: marker.width, escaped: escaped))
                        cursor = marker.end
                    } else {
                        text.formIndex(after: &cursor)
                    }
                    escaped = character == "\\" && !escaped
                }
            }
            start = nextLine
        }
        finishCodeSpans()
        if let fence { ranges.append(fence.start..<text.endIndex) }
        return ranges
    }

    private static func fenceRun(in line: Range<String.Index>, of text: String)
        -> (character: Character, width: Int, end: String.Index)? {
        var cursor = line.lowerBound
        for _ in 0..<3 where cursor < line.upperBound && text[cursor] == " " {
            text.formIndex(after: &cursor)
        }
        guard cursor < line.upperBound else { return nil }
        let character = text[cursor]
        guard character == "`" || character == "~" else { return nil }
        let marker = run(of: character, in: text, from: cursor, to: line.upperBound)
        return marker.width >= 3 ? (character, marker.width, marker.end) : nil
    }

    private static func run(of character: Character, in text: String, from start: String.Index, to limit: String.Index)
        -> (width: Int, end: String.Index) {
        var end = start
        var width = 0
        while end < limit && text[end] == character {
            text.formIndex(after: &end)
            width += 1
        }
        return (width, end)
    }
}
