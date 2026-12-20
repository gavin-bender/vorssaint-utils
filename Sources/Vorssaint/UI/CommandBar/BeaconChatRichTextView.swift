// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

#if BEACON
import SwiftUI
import WebKit

/// Keep the original selectable text while the bundled renderer starts or if it fails.
struct BeaconChatRichTextView: View {
    let text: String
    let segments: [BeaconChatMath.Segment]
    let images: [BeaconChatImage]
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var theme = BeaconTheme.shared
    @State private var height: CGFloat?
    @State private var failed = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if height == nil || failed {
                Text(verbatim: text).textSelection(.enabled)
            }
            if !failed {
                BeaconChatDocument(segments: segments, images: images, color: foreground, accent: accent, surface: surface) {
                    height = $0
                } onFailure: { failed = true }
                    .frame(height: height ?? 1)
                    .opacity(height == nil ? 0 : 1)
                    .accessibilityHidden(height == nil)
            }
        }
    }

    private var foreground: String {
        let fallback: UInt32 = colorScheme == .dark ? 0xffffffff : 0x181818ff
        return String(format: "#%08x", theme.palette?.scheme(colorScheme).foreground ?? fallback)
    }

    private var accent: String {
        let fallback: UInt32 = colorScheme == .dark ? 0x8fcaffff : 0x005aafff
        return String(format: "#%08x", theme.palette?.scheme(colorScheme).accent ?? fallback)
    }

    private var surface: String {
        let fallback: UInt32 = colorScheme == .dark ? 0x262626ff : 0xf5f5f5ff
        let color = theme.palette?.scheme(colorScheme).surface ?? fallback
        return String(format: "#%06x", color >> 8)
    }
}

private struct BeaconChatDocument: NSViewRepresentable {
    let segments: [BeaconChatMath.Segment]
    let images: [BeaconChatImage]
    let color: String
    let accent: String
    let surface: String
    var onHeight: (CGFloat) -> Void
    var onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = Coordinator.dataStore
        configuration.userContentController.add(context.coordinator, name: "beaconChatHeight")
        let webView = Canvas(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        context.coordinator.transparent = BeaconChatWebSurface.useTransparency(in: webView)
        if let page = Coordinator.page {
            webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        } else {
            DispatchQueue.main.async { onFailure() }
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onHeight = onHeight
        coordinator.onFailure = onFailure
        let background = coordinator.transparent ? "transparent" : surface
        let contentChanged = coordinator.segments != segments || coordinator.images != images
        guard contentChanged || coordinator.color != color || coordinator.accent != accent
                || coordinator.background != background else { return }
        coordinator.segments = segments
        coordinator.images = images
        coordinator.color = color
        coordinator.accent = accent
        coordinator.background = background
        if contentChanged { coordinator.render(in: webView) } else { coordinator.updateTheme(in: webView) }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "beaconChatHeight")
        webView.navigationDelegate = nil
    }

    private final class Canvas: WKWebView {
        override func scrollWheel(with event: NSEvent) {
            if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
                super.scrollWheel(with: event)
            } else {
                nextResponder?.scrollWheel(with: event)
            }
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let page = Bundle.main.url(forResource: "message", withExtension: "html", subdirectory: "BeaconMath")
        static let dataStore = WKWebsiteDataStore.nonPersistent()
        var segments: [BeaconChatMath.Segment] = []
        var images: [BeaconChatImage] = []
        var color = ""
        var accent = ""
        var background = ""
        var transparent = false
        var onHeight: ((CGFloat) -> Void)?
        var onFailure: (() -> Void)?
        private var loaded = false

        func render(in webView: WKWebView) {
            guard loaded else { return }
            let parts = segments.map { ["kind": $0.kind.rawValue, "text": $0.text, "source": $0.source] }
            // Pass content as structured arguments, never as HTML or JavaScript source.
            let arguments: [String: Any] = ["parts": parts, "color": color, "accent": accent,
                                            "images": images.map(\.dataURL), "background": background]
            webView.callAsyncJavaScript("renderBeaconMessage(parts, color, accent, images, background)", arguments: arguments,
                                        in: nil, in: .page) { [weak self] result in
                if case .failure = result { self?.onFailure?() }
            }
        }

        func updateTheme(in webView: WKWebView) {
            guard loaded else { return }
            webView.callAsyncJavaScript("styleBeaconMessage(color, accent, background)",
                                        arguments: ["color": color, "accent": accent, "background": background],
                                        in: nil, in: .page, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            render(in: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { onFailure?() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { onFailure?() }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailure?() }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if action.navigationType == .linkActivated, let scheme = url.scheme?.lowercased(),
               scheme == "https" || scheme == "http", url.host != nil, url.user == nil, url.password == nil {
                NSWorkspace.shared.open(url)
            } else if action.targetFrame?.isMainFrame == true, url == Self.page {
                return .allow
            }
            return .cancel
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let value = (message.body as? NSNumber)?.doubleValue,
                  value.isFinite, value > 0 else { return }
            if value > 20_000 { onFailure?() } else { onHeight?(CGFloat(value)) }
        }
    }
}
#endif
