// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

#if BEACON
import WebKit

@MainActor
struct BeaconChatWebSurface {
    static func useTransparency(in view: WKWebView) -> Bool {
        // `underPageBackgroundColor` alone does not suppress WebKit's white page backing.
        // Current WebKit exposes the backing switch through its underscored KVC setter.
        let setters = ["_setDrawsBackground:", "setDrawsBackground:"]
        guard setters.contains(where: { view.responds(to: NSSelectorFromString($0)) }) else { return false }
        view.setValue(false, forKey: "drawsBackground")
        view.underPageBackgroundColor = .clear
        return true
    }
}
#endif
