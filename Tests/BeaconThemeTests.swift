// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum BeaconThemeTests {
    static func run(_ suite: TestSuite) {
        var dismissal = BeaconBarDismissal()
        dismissal.record(display: 42, number: 10)
        suite.expect(dismissal.consume(display: 42, number: 10), "mouse-up does not reopen the dismissed page")
        suite.expect(!dismissal.consume(display: 42, number: 10), "a dismissal is consumed only once")
        dismissal.record(display: 42, number: 11)
        suite.expect(!dismissal.consume(display: 43, number: 11), "clicking another display opens its page")
        dismissal.record(display: 42, number: 12)
        suite.expect(!dismissal.consume(display: 42, number: 13), "a later click can reopen the page")
        let bar = Data("B42 bar 49\nB42 select timer+music\nB42 metric weekly\n".utf8)
        for split in 0...bar.count {
            var parser = BeaconHostCommands()
            var events: [String] = []
            suite.expect(!parser.receive(Data(bar.prefix(split))) { events.append($0) }, "bar never opens settings")
            suite.expect(parser.receive(Data(bar.dropFirst(split)) + Data("S".utf8)) { events.append($0) },
                         "settings are still routed after a bar command")
            suite.expect(events == ["42 bar 49", "42 select timer+music", "42 metric weekly"],
                         "fragmented registration, pairing and AI selection preserve ordering")
        }
        // Matches the frame exercised by OmniWM's BundledBeaconPaletteTests.
        let frame = Data("Pf0ebe6ff 141e28ff 334455ff 10101080 182028ff e0eaf4ff abcdefff ffffff40\n".utf8)
        for split in 0...frame.count {
            var commands = BeaconHostCommands()
            suite.expect(!commands.receive(Data(frame.prefix(split))), "a palette frame never opens settings")
            if split < frame.count {
                suite.expect(commands.palette == nil, "an incomplete frame does not change the palette")
            }
            suite.expect(commands.receive(Data(frame.dropFirst(split)) + Data("SS".utf8)),
                         "coalesced legacy commands still open settings")
            suite.expect(commands.palette?.light.surface == 0xf0ebe6ff, "light roles retain their wire positions")
            suite.expect(commands.palette?.dark.accent == 0xabcdefff, "dark roles retain their wire positions")
            suite.expect(commands.palette?.dark.border == 0xffffff40, "color alpha survives the transport")
        }

        let withWidget = frame + Data("W3a2b22ff dec5acff\n".utf8)
        for split in 0...withWidget.count {
            var parser = BeaconHostCommands()
            _ = parser.receive(withWidget.prefix(split))
            _ = parser.receive(withWidget.dropFirst(split))
            suite.expect(parser.palette?.elevatedSurface == 0x3a2b22ff && parser.palette?.secondaryForeground == 0xdec5acff,
                         "raised buttons and secondary captions use the shell palette across split reads")
            _ = parser.receive(Data("Winvalid 00000000\n".utf8))
            suite.expect(parser.palette?.elevatedSurface == 0x3a2b22ff, "malformed widget roles leave the palette alone")
            _ = parser.receive(frame)
            suite.expect(parser.palette?.elevatedSurface == nil, "a fresh palette clears stale widget colors")
        }
        var commands = BeaconHostCommands()
        suite.expect(commands.receive(Data("S".utf8)), "a legacy host can open settings without sending a palette")
        suite.expect(commands.palette == nil, "an old host or standalone launch has no override")
        _ = commands.receive(frame)
        let original = commands.palette
        suite.expect(!commands.receive(Data("PinvalidS\n".utf8)), "settings bytes inside an invalid frame are ignored")
        suite.expect(commands.palette == original, "malformed frames leave the current palette intact")
        let oversized = "P" + String(repeating: "a", count: 100) + "S\n"
        suite.expect(!commands.receive(Data(oversized.utf8)), "oversized payloads are discarded through the newline")
        suite.expect(commands.palette == original, "an oversized frame does not change the current palette")
        let updated = String(decoding: frame, as: UTF8.self).replacingOccurrences(of: "abcdefff", with: "765432ff")
        suite.expect(!commands.receive(Data(updated.utf8)), "a live palette update never opens settings")
        suite.expect(commands.palette?.dark.accent == 0x765432ff, "a new palette replaces the current colors")
        suite.expect(commands.receive(Data("P\nS".utf8)), "settings still works after a theme reset")
        suite.expect(commands.palette == nil, "an empty palette frame restores the original appearance")
    }
}
