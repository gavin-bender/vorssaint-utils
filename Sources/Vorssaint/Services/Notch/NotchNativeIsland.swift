// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

enum NotchNativeIsland {
    struct Presentation: Equatable {
        let geometry: NotchGeometry
        let satelliteSize: CGSize?
    }

    enum Placement: Equatable {
        case satellite(centerX: CGFloat, top: CGFloat)
        case below(top: CGFloat)
    }

    /// The privacy/status overlay is not an ordinary menu bar item. Match the
    /// Window Server entry observed on the narrow camera display, not app titles.
    static func indicatorBounds() -> [CGRect]? {
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        return windows.compactMap { window in
            guard window[kCGWindowOwnerName as String] as? String == "Window Server",
                  window[kCGWindowName as String] as? String == "StatusIndicator",
                  (window[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"],
                  x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
            return CGRect(x: x, y: y, width: width, height: height)
        }
    }

    static func obstruction(from bounds: [CGRect], primaryTop: CGFloat, camera: CGRect,
                            screen: CGRect, barHeight: CGFloat) -> CGRect? {
        let cameraBand = CGRect(x: camera.minX - barHeight * 2, y: screen.maxY - barHeight,
                                width: camera.width + barHeight * 4, height: barHeight)
        let occupied = bounds.reduce(CGRect.null) { result, bounds in
            let frame = CGRect(x: bounds.minX, y: primaryTop - bounds.maxY,
                               width: bounds.width, height: bounds.height)
            guard screen.contains(frame), frame.intersects(cameraBand), frame.height <= barHeight else { return result }
            return result.union(frame)
        }
        return occupied.isNull ? nil : occupied
    }

    static func diameter(cameraHeight: CGFloat) -> CGFloat { min(40, cameraHeight.rounded(.down)) }

    static func placement(obstruction: CGRect?, regular: CGRect, camera: CGRect, screen: CGRect,
                          barHeight: CGFloat, sideRoom: CGFloat?, showsSatellite: Bool) -> Placement? {
        // Window Server reports the indicator, not the black capsule joining it to the camera.
        guard let obstruction else { return nil }
        let reserved = camera.union(obstruction.insetBy(dx: -10, dy: -6))
        guard regular.intersects(reserved) else { return nil }
        let gap: CGFloat = 8
        let below = min(screen.maxY - barHeight, reserved.minY) - gap
        guard showsSatellite else { return .below(top: below) }

        let diameter = diameter(cameraHeight: camera.height)
        let half = diameter / 2
        let top = camera.midY + half
        let room = max(0, sideRoom ?? 0)
        let left = reserved.minX - gap
        let right = reserved.maxX + gap
        let leftFits = left - diameter >= max(screen.minX + 12, camera.minX - room)
        let rightFits = right + diameter <= min(screen.maxX - 12, camera.maxX + room)
        if rightFits && (!leftFits || right - camera.midX <= camera.midX - left) {
            return .satellite(centerX: right + half, top: top)
        }
        if leftFits { return .satellite(centerX: left - half, top: top) }
        return .satellite(centerX: camera.midX, top: below)
    }
}
