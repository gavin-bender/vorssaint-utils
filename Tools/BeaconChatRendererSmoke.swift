// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import WebKit

/// Build with `swiftc -D BEACON -parse-as-library` and BeaconChatWebSurface.swift; run from the checkout.
@main @MainActor
final class BeaconChatRendererSmoke: NSObject, WKNavigationDelegate {
    private var result: Int32?
    private var transparent = false

    static func main() {
        _ = NSApplication.shared
        let smoke = BeaconChatRendererSmoke()
        let page = URL(fileURLWithPath: "Resources/BeaconMath/message.html").standardizedFileURL
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        smoke.transparent = BeaconChatWebSurface.useTransparency(in: view)
        print("WebKit page backing disabled: \(smoke.transparent)")
        if smoke.transparent, (view.value(forKey: "drawsBackground") as? Bool) != false { exit(1) }
        view.navigationDelegate = smoke
        view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        let deadline = Date().addingTimeInterval(15)
        withExtendedLifetime(view) {
            while smoke.result == nil, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
        }
        if smoke.result == nil { print("WebKit rendering check timed out") }
        exit(smoke.result ?? 2)
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        let prose = """
            ## Summary
            **Bold** and [reference](https://example.invalid/reference) plus https://example.org.

            | Name | Result |
            | --- | --- |
            | Beacon | 42 |

            ```swift
            print("literal $x$")
            ```

            [Local](file:///tmp/private.png) and [Unsafe](javascript:alert(1)).
            ![Screenshot](https://example.invalid/preview.png)
            <script>not executable</script>

            Math:
            """ + " "
        let parts = [
            ["kind": "text", "text": prose, "source": prose],
            ["kind": "inline", "text": "x^2", "source": "$x^2$"],
            ["kind": "display", "text": #"\frac{1}{2}"#, "source": #"\[\frac{1}{2}\]"#]
        ]
        let image = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABAQAAAAA3bvkkAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg=="
        let script = """
            renderBeaconMessage(parts, '#ffffffff', '#8fcaffff', images, background);
            const root = document.getElementById('message');
            const page = document.documentElement;
            const expected = background === 'transparent' ? 'rgba(0, 0, 0, 0)' : 'rgb(49, 40, 33)';
            const activeBackgroundMatches = getComputedStyle(page).backgroundColor === expected;
            styleBeaconMessage('#ffffffff', '#8fcaffff', '#312821');
            const themedFallback = getComputedStyle(page).backgroundColor === 'rgb(49, 40, 33)';
            styleBeaconMessage('#ffffffff', '#8fcaffff', background);
            const raster = root.querySelector('img.tool-image');
            await raster.decode();
            return {
                markdown: !!root.querySelector('h2') && !!root.querySelector('table') && !!root.querySelector('strong'),
                code: root.querySelector('pre code').textContent.includes('literal $x$'),
                anchors: root.querySelectorAll('a[href]').length === 2,
                rawHTML: !root.querySelector('script') && root.textContent.includes('<script>'),
                math: root.querySelectorAll('.katex math').length === 2 && !!root.querySelector('.katex-display'),
                fonts: (await document.fonts.load('16px KaTeX_Main')).length > 0,
                images: root.querySelectorAll('img').length === 1 && raster.naturalWidth === 1,
                remoteOptIn: root.querySelector('button').textContent.includes('example.invalid'),
                background: activeBackgroundMatches && themedFallback
            };
            """
        let background = transparent ? "transparent" : "#312821"
        view.callAsyncJavaScript(script, arguments: ["parts": parts, "images": [image], "background": background], in: nil, in: .page) { result in
            print(result)
            if case .success(let value) = result, let checks = value as? [String: Bool],
               checks.count == 9, checks.values.allSatisfy({ $0 }) { self.result = 0 } else { self.result = 1 }
        }
    }
}
