import AppKit

@MainActor
let auraFlowMainWindowIdentifier = NSUserInterfaceItemIdentifier("AuraFlowMainWindow")
@MainActor
private var auraFlowStoredWindowFrames: [ObjectIdentifier: NSRect] = [:]

@MainActor
private final class AuraFlowMainWindowDelegate: NSObject, NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}

@MainActor
private let auraFlowMainWindowDelegate = AuraFlowMainWindowDelegate()

@MainActor
func configureWindowForClientDecorations(_ window: NSWindow) {
    window.identifier = auraFlowMainWindowIdentifier
    window.isReleasedWhenClosed = false
    window.delegate = auraFlowMainWindowDelegate
    window.animationBehavior = .none
    window.tabbingMode = .disallowed
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.styleMask.insert(.titled)
    window.styleMask.insert(.closable)
    window.styleMask.insert(.miniaturizable)
    window.styleMask.insert(.resizable)
    window.styleMask.insert(.fullSizeContentView)
    window.isMovableByWindowBackground = false
    // The preview covers the complete content area. Declaring the window opaque lets
    // WindowServer skip blending the full video-sized surface with every window below it.
    window.isOpaque = true
    window.backgroundColor = .black
    WindowButtonRowAligner.install(on: window)
}

@MainActor
func mainScreenAspectRatio() -> CGFloat {
    let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)
    guard frame.height != 0 else { return 16.0 / 9.0 }
    return frame.width / frame.height
}

@MainActor
func preferredWindowSize() -> CGSize {
    let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)
    let aspect = mainScreenAspectRatio()
    let width = max(frame.width * 0.5, 960)
    let height = width / aspect
    return CGSize(width: width, height: height)
}

@discardableResult
@MainActor
func bringMainWindowToFront() -> Bool {
    NSApp.activate(ignoringOtherApps: true)

    let mainWindows = NSApp.windows.filter { $0.identifier == auraFlowMainWindowIdentifier }
    let targetWindow = mainWindows.first(where: { $0.isVisible }) ?? mainWindows.first
    guard let window = targetWindow else {
        return false
    }

    removeDuplicateMainWindows(keeping: window)

    if window.isMiniaturized {
        window.deminiaturize(nil)
    }

    ensureWindowIsVisibleOnScreen(window)
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    return true
}

@MainActor
func removeDuplicateMainWindows(keeping targetWindow: NSWindow) {
    for window in NSApp.windows where window.identifier == auraFlowMainWindowIdentifier && window !== targetWindow {
        window.delegate = nil
        window.close()
    }
}

@MainActor
func hasVisibleAuraFlowMainWindow() -> Bool {
    NSApp.windows.contains { window in
        window.identifier == auraFlowMainWindowIdentifier && window.isVisible
    }
}

@MainActor
func ensureWindowIsVisibleOnScreen(_ window: NSWindow) {
    let currentFrame = window.frame
    let screens = NSScreen.screens

    let intersectsVisibleScreen = screens.contains { screen in
        currentFrame.intersects(screen.visibleFrame.insetBy(dx: -40, dy: -40))
    }

    guard !intersectsVisibleScreen else { return }

    let targetScreen = window.screen ?? NSScreen.main ?? screens.first
    guard let targetScreen else { return }

    let visible = targetScreen.visibleFrame
    var targetSize = currentFrame.size
    targetSize.width = min(max(targetSize.width, 760), visible.width)
    targetSize.height = min(max(targetSize.height, 480), visible.height)

    let origin = CGPoint(
        x: visible.midX - (targetSize.width * 0.5),
        y: visible.midY - (targetSize.height * 0.5)
    )
    let targetFrame = NSRect(origin: origin, size: targetSize).integral
    window.setFrame(targetFrame, display: false)
}

/// What a double click on a title bar does, as chosen in System Settings ▸
/// Desktop & Dock ▸ "Double-click a window's title bar to".
enum TitlebarDoubleClickAction: Equatable {
    case zoom
    case minimize
    case none

    static func preferred(in defaults: UserDefaults = .standard) -> Self {
        resolve(setting: defaults.string(forKey: "AppleActionOnDoubleClick"),
                legacyMinimize: defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick"))
    }

    static func resolve(setting: String?, legacyMinimize: Bool) -> Self {
        switch setting {
        case "Minimize": return .minimize
        case "None": return .none
        // "Maximize" (Zoom) and "Fill" both enlarge the window to the screen
        // and back again, which is what AuraFlow's quick zoom does.
        case .some: return .zoom
        // Before the choice existed, a checkbox could switch it to Minimize.
        case nil: return legacyMinimize ? .minimize : .zoom
        }
    }
}

/// The custom title bar area answers a double click the way a native title bar
/// does, so every part of it behaves the same.
@MainActor
func performTitlebarDoubleClick(_ window: NSWindow, action: TitlebarDoubleClickAction = .preferred()) {
    // A full-screen window has no size to toggle, just as with a native title bar.
    guard !window.styleMask.contains(.fullScreen) else { return }
    switch action {
    case .zoom: toggleFastWindowZoom(window)
    case .minimize: window.performMiniaturize(nil)
    case .none: break
    }
}

/// How far a window has grown into the usable part of its screen: 0 while any
/// edge is more than `ramp` points away from the screen's, 1 once it fills it.
///
/// The layout eases its margins along this value, so while the window zooms
/// the controls travel with it instead of jumping on the animation's last frame.
func windowZoomProgress(_ frame: NSRect, visibleFrame: NSRect, ramp: CGFloat = 160) -> CGFloat {
    let gap = max(abs(frame.minX - visibleFrame.minX), abs(frame.minY - visibleFrame.minY),
                  abs(frame.maxX - visibleFrame.maxX), abs(frame.maxY - visibleFrame.maxY))
    if windowFrameFillsScreen(frame, visibleFrame: visibleFrame) { return 1 }
    let linear = min(1, max(0, 1 - gap / ramp))
    return linear * linear * (3 - 2 * linear)
}

/// The margins between the window edges and the floating panels.
struct WindowOverlayPadding: Equatable {
    var top: CGFloat
    var bottom: CGFloat

    static let windowed = WindowOverlayPadding(top: 18, bottom: 24)
    /// A window that fills the screen leaves more room under the menu bar and above the Dock.
    static let zoomed = WindowOverlayPadding(top: 38, bottom: 54)
    static let fullScreen = WindowOverlayPadding(top: 38, bottom: 68)

    /// Whole points, so text and glass edges stay sharp at every step.
    static func eased(zoomProgress: CGFloat) -> WindowOverlayPadding {
        let t = min(1, max(0, zoomProgress))
        return WindowOverlayPadding(
            top: (windowed.top + (zoomed.top - windowed.top) * t).rounded(),
            bottom: (windowed.bottom + (zoomed.bottom - windowed.bottom) * t).rounded())
    }
}

/// Whether a window covers the usable part of its screen, however it got there.
func windowFrameFillsScreen(_ frame: NSRect, visibleFrame: NSRect) -> Bool {
    let tolerance: CGFloat = 2
    return abs(frame.minX - visibleFrame.minX) <= tolerance
        && abs(frame.minY - visibleFrame.minY) <= tolerance
        && abs(frame.maxX - visibleFrame.maxX) <= tolerance
        && abs(frame.maxY - visibleFrame.maxY) <= tolerance
}

/// Enlarges the window to the screen, or returns it to its earlier size.
///
/// It decides from the window's current frame, not from what it did last, so
/// it also undoes the Zoom button and Window ▸ Zoom, and a window the user has
/// resized since is enlarged again instead of jumping to an old size.
@MainActor
func toggleFastWindowZoom(_ window: NSWindow) {
    let windowID = ObjectIdentifier(window)
    let currentFrame = window.frame
    let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? currentFrame

    guard windowFrameFillsScreen(currentFrame, visibleFrame: visibleFrame) else {
        auraFlowStoredWindowFrames[windowID] = currentFrame
        window.setFrame(visibleFrame, display: false, animate: true)
        return
    }
    if let restoredFrame = auraFlowStoredWindowFrames.removeValue(forKey: windowID) {
        window.setFrame(restoredFrame, display: false, animate: true)
    } else if window.isZoomed {
        // Enlarged by the Zoom button or menu: macOS kept the earlier size.
        window.zoom(nil)
    }
}
