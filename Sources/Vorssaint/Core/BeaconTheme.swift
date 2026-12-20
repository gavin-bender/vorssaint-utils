// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Beacon sees an outside mouse-down before OmniWM's button sends its
/// action on mouse-up. A single click should only dismiss the page once.
struct BeaconBarDismissal {
    private var press: (display: UInt32, number: UInt32)?

    mutating func record(display: UInt32, number: UInt32) {
        press = (display, number)
    }

    mutating func consume(display: UInt32, number: UInt32) -> Bool {
        defer { press = nil }
        return press?.display == display && press?.number == number
    }
}

struct BeaconPalette: Equatable {
    struct Scheme: Equatable {
        let surface, foreground, accent, border: UInt32

        var surfaceColor: Color { Self.color(surface) }
        var foregroundColor: Color { Self.color(foreground) }
        var accentColor: Color { Self.color(accent) }
        var borderColor: Color { Self.color(border) }

        fileprivate static func color(_ rgba: UInt32) -> Color {
            func channel(_ shift: Int) -> Double { Double((rgba >> shift) & 0xff) / 255 }
            return Color(.sRGB, red: channel(24), green: channel(16), blue: channel(8), opacity: channel(0))
        }
    }

    let light, dark: Scheme
    var elevatedSurface: UInt32?
    var secondaryForeground: UInt32?

    init?(payload: [UInt8]) {
        let fields = String(decoding: payload, as: UTF8.self).split(separator: " ", omittingEmptySubsequences: false)
        let colors = fields.compactMap { field -> UInt32? in
            guard field.count == 8, field.allSatisfy(\.isHexDigit) else { return nil }
            return UInt32(field, radix: 16)
        }
        guard fields.count == 8, colors.count == 8 else { return nil }
        light = Scheme(surface: colors[0], foreground: colors[1], accent: colors[2], border: colors[3])
        dark = Scheme(surface: colors[4], foreground: colors[5], accent: colors[6], border: colors[7])
    }

    func scheme(_ appearance: ColorScheme) -> Scheme { appearance == .dark ? dark : light }
}

/// Nil outside a hosted popout. Match the same surface, raised controls
/// and secondary labels as ShellDefault/lib/skin.luau.
struct BeaconWidgetStyle {
    let surface, raised, foreground, secondary, accent: Color

    init(_ palette: BeaconPalette?) {
        surface = palette?.dark.surfaceColor ?? Color(nsColor: .windowBackgroundColor)
        raised = palette?.elevatedSurface.map(BeaconPalette.Scheme.color) ?? Color(nsColor: .controlBackgroundColor)
        foreground = palette?.dark.foregroundColor ?? .white
        secondary = palette?.secondaryForeground.map(BeaconPalette.Scheme.color) ?? .white.opacity(0.75)
        accent = palette?.dark.accentColor ?? .accentColor
    }
}

private struct BeaconWidgetKey: EnvironmentKey {
    static let defaultValue: BeaconWidgetStyle? = nil
}

extension EnvironmentValues {
    var beaconWidget: BeaconWidgetStyle? {
        get { self[BeaconWidgetKey.self] }
        set { self[BeaconWidgetKey.self] = newValue }
    }
}

struct BeaconHostCommands {
    private enum Frame { case command, palette, widget, bar, discard }
    private var frame = Frame.command
    private var payload: [UInt8] = []
    private(set) var palette: BeaconPalette?

    // Pipes may split or coalesce writes. S is a standalone settings request;
    // P carries eight RRGGBBAA fields and a newline, or just a newline to reset.
    mutating func receive(_ data: Data, bar: (String) -> Void = { _ in }) -> Bool {
        var openSettings = false
        for byte in data {
            switch frame {
            case .command:
                if byte == UInt8(ascii: "S") { openSettings = true }
                if byte == UInt8(ascii: "P") { frame = .palette }
                if byte == UInt8(ascii: "B") { frame = .bar }
                if byte == UInt8(ascii: "W") { frame = .widget }
            case .palette, .widget, .bar:
                if byte == UInt8(ascii: "\n") {
                    if case .bar = frame { bar(String(decoding: payload, as: UTF8.self)) }
                    else if case .widget = frame {
                        let fields = String(decoding: payload, as: UTF8.self).split(separator: " ", omittingEmptySubsequences: false)
                        if fields.count == 2, fields.allSatisfy({ $0.count == 8 && $0.allSatisfy(\.isHexDigit) }),
                           let raised = UInt32(fields[0], radix: 16), let secondary = UInt32(fields[1], radix: 16) {
                            palette?.elevatedSurface = raised
                            palette?.secondaryForeground = secondary
                        }
                    } else if payload.isEmpty { palette = nil }
                    else if let next = BeaconPalette(payload: payload) { palette = next }
                    payload.removeAll(keepingCapacity: true)
                    frame = .command
                } else if payload.count < 8 * 8 + 7 {
                    payload.append(byte)
                } else {
                    payload.removeAll(keepingCapacity: true)
                    frame = .discard
                }
            case .discard:
                if byte == UInt8(ascii: "\n") { frame = .command }
            }
        }
        return openSettings
    }
}

@MainActor
final class BeaconTheme: ObservableObject {
    static let shared = BeaconTheme()
    @Published private(set) var palette: BeaconPalette?
    private var commands = BeaconHostCommands()

    func receive(_ data: Data, bar: (String) -> Void = { _ in }) -> Bool {
        let openSettings = commands.receive(data, bar: bar)
        if palette != commands.palette { palette = commands.palette }
        return openSettings
    }
}
