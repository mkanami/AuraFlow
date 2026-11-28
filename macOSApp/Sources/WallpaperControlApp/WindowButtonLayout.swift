import CoreGraphics

/// Scale the native button group about the window's top-leading corner. One
/// factor preserves circles, spacing and native insets together.
enum WindowButtonLayout {
    static func scale(nativeFrames: [CGRect], playbackFrame: CGRect, clearance: CGFloat = 2) -> CGFloat {
        guard !nativeFrames.isEmpty, playbackFrame.width > 0 else { return 1 }
        let extent = nativeFrames.reduce(CGRect.null) { $0.union($1) }
        guard extent.maxX > 0, extent.maxY > 0 else { return 1 }
        // The group fits either above the panels or beside them. Grow back to
        // its exact native geometry as the horizontal space becomes available.
        let verticalFit = (playbackFrame.minY - clearance) / extent.maxY
        let horizontalFit = (playbackFrame.minX - clearance) / extent.maxX
        return min(1, max(0, max(verticalFit, horizontalFit)))
    }

    static func frame(native: CGRect, scale: CGFloat) -> CGRect {
        native.applying(CGAffineTransform(scaleX: scale, y: scale))
    }
}
