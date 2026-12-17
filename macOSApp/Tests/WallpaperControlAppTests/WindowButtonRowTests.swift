import AppKit
import Testing
@testable import WallpaperControlApp

/// The close, minimize and zoom buttons sat low on the Speed/Volume row and
/// close to the window's rounded left edge. They now sit inset from the
/// top-left corner, as in macOS 26 toolbar windows, at every window size.
@MainActor
@Suite(.serialized) struct WindowButtonRowTests {
    @Test func layoutCentresTheButtonsAndGrowsTheTitleBarToHoldThem() {
        let layout = WindowButtonRowLayout.resolve(
            rowCenterFromTop: 38, nativeTitlebarHeight: 32, nativeButtonCenterFromTop: 16, buttonHeight: 14)
        #expect(layout.buttonCenterFromTop == 38)
        #expect(layout.containerHeight == 53)
        #expect(layout.containerHeight >= layout.buttonCenterFromTop + 7)
    }

    @Test func layoutNeverMovesTheButtonsAboveTheirNativePlace() {
        for center: CGFloat? in [nil, 0, 10, 16] {
            let layout = WindowButtonRowLayout.resolve(
                rowCenterFromTop: center, nativeTitlebarHeight: 32, nativeButtonCenterFromTop: 16, buttonHeight: 14)
            #expect(layout == WindowButtonRowLayout(containerHeight: 32, buttonCenterFromTop: 16))
        }
    }

    private func makeWindow() -> (NSWindow, NSSlider) {
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.contentView = NSView()
        let slider = NSSlider(frame: NSRect(x: 300, y: 560 - 60, width: 300, height: 40))
        window.contentView?.addSubview(slider)
        configureWindowForClientDecorations(window)
        window.orderBack(nil)
        return (window, slider)
    }

    private func buttonCentresFromTop(_ window: NSWindow) -> [CGFloat] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { type in
            guard let button = window.standardWindowButton(type), let titlebar = button.superview else { return nil }
            return titlebar.bounds.height - button.frame.midY
        }
    }

    private func settle(_ window: NSWindow) {
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    private func buttonFrames(_ window: NSWindow) -> [NSRect] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { type in
            guard let button = window.standardWindowButton(type), let theme = window.contentView?.superview
            else { return nil }
            return button.convert(button.bounds, to: theme)
        }
    }

    @Test func buttonsSitInsetFromTheCornerThroughResizesAndKeepTheirClicks() throws {
        let (window, slider) = makeWindow()
        defer { window.orderOut(nil) }
        settle(window)
        let metrics = WindowButtonRowMetrics.self
        for size in [NSSize(width: 900, height: 560), NSSize(width: 1200, height: 800),
                     NSSize(width: 760, height: 480), NSSize(width: 1000, height: 620)] {
            window.setContentSize(size)
            settle(window)
            #expect(buttonCentresFromTop(window) == Array(repeating: metrics.centerFromTop, count: 3), "at \(size)")
            let frames = buttonFrames(window)
            #expect(frames.first?.minX == metrics.closeLeading, "at \(size)")
            // The native pitch between the buttons is kept.
            #expect(frames.count == 3 && frames[1].minX > frames[0].maxX && frames[2].minX > frames[1].maxX)
            #expect((frames.last?.maxX ?? .infinity) <= metrics.rowTrailing, "at \(size)")
        }

        let theme = try #require(window.contentView?.superview)
        let close = try #require(window.standardWindowButton(.closeButton))
        let closeCentre = close.convert(NSPoint(x: close.bounds.midX, y: close.bounds.midY), to: theme)
        let closeHit = try #require(theme.hitTest(closeCentre))
        #expect(closeHit === close || closeHit.isDescendant(of: close))
        // The taller title bar must not take clicks from the bar under it.
        let sliderPoint = slider.convert(NSPoint(x: slider.bounds.midX, y: slider.bounds.midY), to: theme)
        let hit = try #require(theme.hitTest(sliderPoint))
        #expect(hit === slider || hit.isDescendant(of: slider))
    }

    @Test func withoutARowTheButtonsKeepTheirNativePlace() throws {
        let plain = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 950, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        plain.titlebarAppearsTransparent = true
        plain.titleVisibility = .hidden
        plain.orderBack(nil)
        defer { plain.orderOut(nil) }
        settle(plain)
        let (window, _) = makeWindow()
        defer { window.orderOut(nil) }
        let aligner = try #require(WindowButtonRowAligner.aligner(for: window))
        aligner.rowCenterFromTop = nil
        aligner.closeLeading = nil
        window.setContentSize(NSSize(width: 950, height: 600))
        settle(window)
        #expect(buttonCentresFromTop(window) == buttonCentresFromTop(plain))
        #expect(buttonFrames(window).map(\.minX) == buttonFrames(plain).map(\.minX))
    }
}
