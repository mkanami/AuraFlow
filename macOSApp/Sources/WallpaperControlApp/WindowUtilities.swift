import AppKit

@MainActor
let auraFlowMainWindowIdentifier = NSUserInterfaceItemIdentifier("AuraFlowMainWindow")
@MainActor
private var auraFlowStoredWindowFrames: [ObjectIdentifier: NSRect] = [:]

@MainActor
private final class AuraFlowMainWindowDelegate: NSObject, NSWindowDelegate {
    private var pendingButtonLayouts = Set<ObjectIdentifier>()
    private var positioningWindows = Set<ObjectIdentifier>()
    private var buttonObservers: [ObjectIdentifier: (ids: Set<ObjectIdentifier>, tokens: [NotificationObserverLifetime])] = [:]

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
        positionStandardWindowButtons(for: window)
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
            positionStandardWindowButtons(for: window)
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
        var tokens = buttons.map { button in
            button.postsFrameChangedNotifications = true
            return NotificationObserverLifetime(center.addObserver(
                forName: NSView.frameDidChangeNotification, object: button, queue: .main
            ) { [weak window] _ in
                MainActor.assumeIsolated {
                    if let window { self.scheduleButtonLayout(for: window) }
                }
            })
        }
        tokens.append(NotificationObserverLifetime(center.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                self.buttonObservers.removeValue(forKey: id)
                self.pendingButtonLayouts.remove(id)
            }
        }))
        buttonObservers[id] = (ids, tokens)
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
    let buttonColors: [(NSWindow.ButtonType, NSColor)] = [
        (.closeButton, NSColor(srgbRed: 1.0, green: 95.0 / 255.0, blue: 87.0 / 255.0, alpha: 1.0)),
        (.miniaturizeButton, NSColor(srgbRed: 1.0, green: 189.0 / 255.0, blue: 46.0 / 255.0, alpha: 1.0)),
        (.zoomButton, NSColor(srgbRed: 40.0 / 255.0, green: 205.0 / 255.0, blue: 65.0 / 255.0, alpha: 1.0))
    ]
    for (buttonType, color) in buttonColors {
        guard let button = window.standardWindowButton(buttonType) else { continue }
        button.isHidden = false
        button.alphaValue = 1.0
        button.wantsLayer = true
        button.isBordered = false
        button.image = nil
        button.alternateImage = nil
        button.contentTintColor = .clear
        button.bezelColor = .clear
        button.layer?.shadowOpacity = 0
        button.layer?.backgroundColor = color.cgColor
        button.layer?.cornerRadius = max(button.bounds.height * 0.5, 0)
        button.layer?.masksToBounds = true
        button.layer?.borderWidth = 0
        if #available(macOS 10.14, *) {
            button.appearance = NSAppearance(named: .aqua)
        }
        button.needsDisplay = true
    }
    auraFlowMainWindowDelegate.updateButtonLayout(for: window)
}

@MainActor
private func positionStandardWindowButtons(for window: NSWindow) {
    // Full-screen controls belong to the system's revealable titlebar.
    guard !window.styleMask.contains(.fullScreen), let content = window.contentView else { return }
    let windowTop = content.convert(content.bounds, to: nil).maxY
    // Keep native-size controls in the strip above the existing playback pills.
    // Moving the chrome leaves every panel's layout and appearance unchanged.
    let topInset: CGFloat = 2
    for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
        guard let button = window.standardWindowButton(type), let parent = button.superview else { continue }
        let current = button.convert(button.bounds, to: nil)
        let target = parent.convert(current.offsetBy(dx: 0, dy: windowTop - topInset - current.maxY), from: nil)
        if abs(button.frame.minY - target.minY) > 0.01 {
            button.setFrameOrigin(NSPoint(x: button.frame.minX, y: target.minY))
        }
    }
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
