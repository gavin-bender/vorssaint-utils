// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import QuartzCore
import Combine

/// Animate a single click-through capsule across the menu bar. The real search
/// panel owns input throughout, and never resizes or reflows for the animation.
final class CommandBarSpotlightMotion {
    // Above menu-bar widgets, including OmniWM's two workspace bar panels.
    static let level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 4)
    private var overlay: OverlayPanel?
    private weak var content: CALayer?
    private let fadeKey = "spotlightReveal"

    func cancel() {
        let window = overlay
        overlay = nil
        window?.orderOut(nil)
        content?.removeAnimation(forKey: fadeKey)
        content = nil
    }

    func open(_ layout: CommandBarSpotlightLayout, panel: NSPanel) {
        cancel()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        panel.contentView?.wantsLayer = true
        content = panel.contentView?.layer
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0, 1]
        fade.keyTimes = [0, 0.46, 1]
        fade.duration = 0.24
        content?.add(fade, forKey: fadeKey)
        animate(layout, opening: true)
    }

    func close(_ layout: CommandBarSpotlightLayout, completion: @escaping () -> Void) {
        let interrupted = overlay != nil
        cancel()
        guard !interrupted, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            completion()
            return
        }
        animate(layout, opening: false, completion: completion)
    }

    private func animate(_ layout: CommandBarSpotlightLayout, opening: Bool, completion: (() -> Void)? = nil) {
        let field = layout.frame(height: layout.compactHeight)
        let area = layout.source.union(field)
        let window = OverlayPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        window.level = Self.level
        window.collectionBehavior = NotchPanel.overlayCollectionBehavior
        window.animationBehavior = .none
        window.ignoresMouseEvents = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        let root = CALayer()
        let view = NSView(frame: CGRect(origin: .zero, size: area.size))
        view.layer = root
        view.wantsLayer = true
        window.contentView = view
        overlay = window

        let capsule = CALayer()
        capsule.backgroundColor = NSColor.black.cgColor
        capsule.cornerCurve = .continuous
        let start = opening ? layout.source : field
        let end = opening ? field : layout.source
        func center(_ rect: CGRect) -> CGPoint {
            CGPoint(x: rect.midX - area.minX, y: rect.midY - area.minY)
        }
        func change(_ key: String, _ from: Any, _ to: Any) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = from
            animation.toValue = to
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.75, 0.16, 1)
            return animation
        }
        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = opening ? [0.95, 1, 0] : [layout.joinsCamera ? 1.0 : 0.28, 0.95, 0]
        opacity.keyTimes = opening ? [0, 0.48, 1] : [0, 0.5, 1]
        let group = CAAnimationGroup()
        group.duration = opening ? 0.24 : 0.17
        group.animations = [
            change("position", center(start), center(end)),
            change("bounds.size", start.size, end.size),
            change("cornerRadius", min(layout.cornerRadius, start.height / 2), min(layout.cornerRadius, end.height / 2)),
            opacity
        ]
        group.animations?.forEach { $0.duration = group.duration }
        capsule.opacity = 0
        capsule.bounds = CGRect(origin: .zero, size: end.size)
        capsule.position = center(end)
        root.addSublayer(capsule)
        window.orderFrontRegardless()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak window] in
            guard let self, let window, self.overlay === window else { return }
            self.cancel()
            completion?()
        }
        capsule.add(group, forKey: "island")
        CATransaction.commit()
    }
}

/// The compact view replaces the results immediately. Keep its glass filling
/// the panel while the panel contracts, even across repeated fitting passes.
final class CommandBarSpotlightMorph: ObservableObject {
    @Published private(set) var expansion: CGFloat = 0
    private var compact = true
    @Published private(set) var returnHeight: CGFloat?

    // Capture the panel before SwiftUI removes the list. Its hosting view
    // and the NSPanel must agree on the height during every animation frame.
    func prepare(compact: Bool, height: CGFloat?) {
        returnHeight = compact && !self.compact ? height : nil
    }
    private var animation: Task<Void, Never>?

    func cancel() {
        animation?.cancel()
        animation = nil
    }

    func reset(compact: Bool) {
        cancel()
        self.compact = compact
        returnHeight = nil
        expansion = compact ? 0 : 1
    }

    func resize(_ panel: NSPanel, layout: CommandBarSpotlightLayout, compact: Bool, height: CGFloat) {
        let target = layout.frame(height: compact ? layout.compactHeight : height)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            reset(compact: compact)
            panel.setFrame(target, display: true)
            return
        }
        // Results need their full height immediately. Only animate height on
        // the return trip, when no result rows are being measured.
        if !compact { panel.setFrame(target, display: true) }
        guard self.compact != compact else {
            if compact && animation == nil { panel.setFrame(target, display: true) }
            return
        }
        cancel()
        self.compact = compact
        let from = expansion
        let initialHeight = returnHeight ?? panel.frame.height
        let start = CACurrentMediaTime()
        animation = Task { @MainActor [weak self, weak panel] in
            while !Task.isCancelled {
                guard let self, let panel else { return }
                let t = (CACurrentMediaTime() - start) / 0.24
                self.expansion = CommandBarSpotlightLayout.interpolate(from: from, to: compact ? 0 : 1, progress: t)
                if compact {
                    let h = CommandBarSpotlightLayout.interpolate(from: initialHeight, to: target.height, progress: t)
                    self.returnHeight = t >= 1 ? nil : h
                    panel.setFrame(layout.frame(height: h), display: true)
                }
                if t >= 1 {
                    self.animation = nil
                    return
                }
                try? await Task.sleep(nanoseconds: 8_333_333)
            }
        }
    }
}
