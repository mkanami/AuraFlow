import AppKit

@MainActor
let auraFlowMainWindowIdentifier = NSUserInterfaceItemIdentifier("AuraFlowMainWindow")
@MainActor
private var auraFlowStoredWindowFrames: [ObjectIdentifier: NSRect] = [:]

private struct NativeWindowButtonGeometry {
    let frameFromTopLeading: NSRect
    let bounds: NSRect
}

@MainActor
private final class AuraFlowMainWindowDelegate: NSObject, NSWindowDelegate {
    private var pendingButtonLayouts = Set<ObjectIdentifier>()
    private var positioningWindows = Set<ObjectIdentifier>()
    private var buttonObservers: [ObjectIdentifier: (ids: Set<ObjectIdentifier>, tokens: [NotificationObserverLifetime])] = [:]
    private var nativeButtonGeometry: [ObjectIdentifier: [NSWindow.ButtonType: NativeWindowButtonGeometry]] = [:]

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    func windowDidResize(_ notification: Notification) { updateButtonLayout(notification) }
    func windowDidChangeScreen(_ notification: Notification) { updateButtonLayout(notification) }
    func windowDidChangeBackingProperties(_ notification: Notification) { updateButtonLayout(notification) }
    func windowDidExitFullScreen(_ notification: Notification) { updateButtonLayout(notification) }

    private func updateButtonLayout(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        updateButtonLayout(for: window)
    }

    func updateButtonLayout(for window: NSWindow) {
        let id = ObjectIdentifier(window)
        observeButtonFrames(for: window)
        guard positioningWindows.insert(id).inserted else { return }
        positionButtons(for: window)
        positioningWindows.remove(id)
        scheduleButtonLayout(for: window)
    }

    private func scheduleButtonLayout(for window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard !window.styleMask.contains(.fullScreen), !positioningWindows.contains(id) else { return }
        guard pendingButtonLayouts.insert(id).inserted else { return }
        // Activation and native titlebar drawing can reset frames after all
        // resize/focus callbacks have finished. Observe those actual frame
        // changes, rather than assuming one deferred resize pass is the last.
        DispatchQueue.main.async { [weak window] in
            self.pendingButtonLayouts.remove(id)
            guard let window, self.buttonObservers[id] != nil,
                  !window.styleMask.contains(.fullScreen) else { return }
            self.positioningWindows.insert(id)
            window.contentView?.superview?.layoutSubtreeIfNeeded()
            self.observeButtonFrames(for: window)
            self.positionButtons(for: window)
            self.positioningWindows.remove(id)
        }
    }

    private func observeButtonFrames(for window: NSWindow) {
        let id = ObjectIdentifier(window)
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
        let ids = Set(buttons.map(ObjectIdentifier.init))
        guard buttonObservers[id]?.ids != ids else { return }
        let center = NotificationCenter.default
        var tokens = buttons.flatMap { button in
            button.postsFrameChangedNotifications = true
            button.postsBoundsChangedNotifications = true
            return [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification].map { name in
                NotificationObserverLifetime(center.addObserver(
                    forName: name, object: button, queue: .main
                ) { [weak window] _ in
                    MainActor.assumeIsolated {
                        if let window { self.scheduleButtonLayout(for: window) }
                    }
                })
            }
        }
        tokens.append(NotificationObserverLifetime(center.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                self.buttonObservers.removeValue(forKey: id)
                self.pendingButtonLayouts.remove(id)
                self.nativeButtonGeometry.removeValue(forKey: id)
            }
        }))
        buttonObservers[id] = (ids, tokens)
    }

    private func positionButtons(for window: NSWindow) {
        // The revealable full-screen titlebar remains managed by AppKit.
        guard !window.styleMask.contains(.fullScreen), let content = window.contentView else { return }
        let windowBounds = content.convert(content.bounds, to: nil)
        guard windowBounds.width > 0, windowBounds.height > 0 else { return }
        let id = ObjectIdentifier(window)
        let rightToLeft = window.windowTitlebarLayoutDirection == .rightToLeft
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        if nativeButtonGeometry[id] == nil {
            var geometry: [NSWindow.ButtonType: NativeWindowButtonGeometry] = [:]
            for type in types {
                guard let button = window.standardWindowButton(type) else { continue }
                let frame = button.convert(button.bounds, to: nil)
                let top = windowBounds.maxY - frame.maxY
                guard frame.width > 0, frame.height > 0, top >= 0 else { return }
                let leading = rightToLeft ? windowBounds.maxX - frame.maxX : frame.minX - windowBounds.minX
                geometry[type] = NativeWindowButtonGeometry(frameFromTopLeading:
                    NSRect(x: leading, y: top, width: frame.width, height: frame.height), bounds: button.bounds)
            }
            guard geometry.count == types.count else { return }
            nativeButtonGeometry[id] = geometry
        }
        guard let geometry = nativeButtonGeometry[id] else { return }
        // Reserve the existing playback row without changing its layout. Using
        // the full row also keeps chrome stable when individual panels hide.
        let playbackWidth = WallpaperPlaybackOverlayLayout.width(
            available: max(0, windowBounds.width - 48), includesVolume: true)
        let playback = NSRect(x: (windowBounds.width - playbackWidth) / 2,
            y: 18, width: playbackWidth, height: 44)
        let scale = WindowButtonLayout.scale(nativeFrames: geometry.values.map(\.frameFromTopLeading),
            playbackFrame: playback)
        for type in types {
            guard let button = window.standardWindowButton(type), let parent = button.superview,
                  let native = geometry[type] else { continue }
            let scaled = WindowButtonLayout.frame(native: native.frameFromTopLeading, scale: scale)
            let x = rightToLeft ? windowBounds.maxX - scaled.maxX : windowBounds.minX + scaled.minX
            let frame = NSRect(x: x, y: windowBounds.maxY - scaled.maxY,
                width: scaled.width, height: scaled.height)
            let target = parent.convert(frame, from: nil)
            if button.frame != target { button.frame = target }
            // Native drawing and hover glyphs keep their original coordinate
            // space, so the view transform scales both axes equally.
            let bounds = button.bounds
            if abs(bounds.minX - native.bounds.minX) > 0.001 || abs(bounds.minY - native.bounds.minY) > 0.001 ||
                abs(bounds.width - native.bounds.width) > 0.001 || abs(bounds.height - native.bounds.height) > 0.001 {
                button.bounds = native.bounds
            }
        }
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
    applyStandardWindowButtonAppearance(for: window)
}

@MainActor
func applyStandardWindowButtonAppearance(for window: NSWindow) {
    // Preserve the system's colors, inactive state, border and hover symbols.
    auraFlowMainWindowDelegate.updateButtonLayout(for: window)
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

@MainActor
func toggleFastWindowZoom(_ window: NSWindow) {
    let windowID = ObjectIdentifier(window)
    let targetFrame: NSRect

    if let restoredFrame = auraFlowStoredWindowFrames.removeValue(forKey: windowID) {
        targetFrame = restoredFrame
    } else {
        let currentFrame = window.frame
        let targetVisibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? currentFrame
        let needsZoom = !currentFrame.equalTo(targetVisibleFrame)

        guard needsZoom else { return }

        auraFlowStoredWindowFrames[windowID] = currentFrame
        targetFrame = targetVisibleFrame
    }

    window.setFrame(targetFrame, display: false, animate: true)
}
