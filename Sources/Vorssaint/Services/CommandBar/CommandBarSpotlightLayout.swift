// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Screen coordinates captured at invocation. A moving pointer must not drag
/// an open search across displays as asynchronous results resize the list.
struct CommandBarSpotlightLayout {
    static let fieldHeight: CGFloat = 80
    let source: CGRect
    let visible: CGRect
    let width: CGFloat
    let top: CGFloat
    let cameraInset: CGFloat
    var joinsCamera: Bool { cameraInset > 0 }

    // Cover the menu-bar widgets as well as the cutout. Their band can extend
    // beyond the safe area, and the reported menu bar disappears in fullscreen.
    var blackBandHeight: CGFloat {
        guard joinsCamera else { return 0 }
        return min(cameraInset + 16, max(cameraInset + 8, top - visible.maxY))
    }

    var compactHeight: CGFloat { cameraInset + Self.fieldHeight }
    var cornerRadius: CGFloat { compactHeight / 2 }

    static func interpolate(from start: CGFloat, to end: CGFloat, progress: CGFloat) -> CGFloat {
        let t = min(1, max(0, progress))
        return start + (end - start) * t * t * (3 - 2 * t)
    }

    func cornerRadius(expansion: CGFloat) -> CGFloat {
        cornerRadius + (30 - cornerRadius) * min(max(expansion, 0), 1)
    }

    init(screen: CGRect, visible: CGRect, safeTop: CGFloat, leftEdge: CGFloat?, rightEdge: CGFloat?,
         cameraPill: CGRect? = nil) {
        self.visible = visible
        let center: CGFloat
        let sourceWidth: CGFloat
        if safeTop > 0, let leftEdge, let rightEdge, leftEdge >= screen.minX,
           rightEdge <= screen.maxX, rightEdge > leftEdge, rightEdge - leftEdge < screen.width / 2 {
            center = (leftEdge + rightEdge) / 2
            sourceWidth = rightEdge - leftEdge
        } else {
            center = screen.midX
            sourceWidth = 94
        }
        width = min(536, max(1, visible.width - 32))
        if safeTop > 0 {
            // The island and the search field share a single black surface.
            // Only the text moves below the camera, never the window itself.
            let margin = cameraPill.map { screen.maxY - $0.maxY } ?? min(5, safeTop / 4)
            top = screen.maxY - margin
            cameraInset = safeTop - margin
            source = CGRect(x: center - sourceWidth / 2, y: screen.maxY - safeTop,
                            width: sourceWidth, height: cameraInset)
        } else {
            source = CGRect(x: center - sourceWidth / 2, y: screen.maxY - 12,
                            width: sourceWidth, height: 12)
            top = min(visible.maxY, source.minY) - 12
            cameraInset = 0
        }
    }

    func frame(height: CGFloat) -> CGRect {
        let x = min(max(source.midX - width / 2, visible.minX + 16), visible.maxX - width - 16)
        let height = min(height, max(1, top - visible.minY - 16))
        return CGRect(x: x.rounded(), y: top - height, width: width, height: height)
    }
}
