// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum BeaconThemeTests {
    static func run(_ suite: TestSuite) {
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
