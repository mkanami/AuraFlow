import AppKit
import Testing
@testable import WallpaperControlApp

/// The close, minimize and zoom buttons stayed at macOS's default place while
/// the Speed/Volume bar moved down as the window grew. They now share the
/// bar's row at every window size, like toolbar windows in macOS apps.
@MainActor
@Suite(.serialized) struct WindowButtonRowTests {
    @Test func layoutCentresTheButtonsOnTheBarAndGrowsTheTitleBarToHoldThem() {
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

    @Test func theRowFollowsTheBarFromAWindowToAZoomedWindow() {
        let bar = WindowButtonRowMetrics.defaultPlaybackBarHeight
        let windowed = WindowButtonRowMetrics.rowCenterFromTop(
            topOverlayPadding: WindowOverlayPadding.windowed.top, playbackBarHeight: bar)
        let zoomed = WindowButtonRowMetrics.rowCenterFromTop(
            topOverlayPadding: WindowOverlayPadding.zoomed.top, playbackBarHeight: bar)
        #expect(windowed == WindowOverlayPadding.windowed.top + bar / 2)
        #expect(zoomed - windowed == WindowOverlayPadding.zoomed.top - WindowOverlayPadding.windowed.top)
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

    @Test func buttonsStayOnTheBarRowThroughResizesAndKeepTheirClicks() throws {
        let (window, slider) = makeWindow()
        defer { window.orderOut(nil) }
        let aligner = try #require(WindowButtonRowAligner.aligner(for: window))
        aligner.rowCenterFromTop = 38
        settle(window)
        #expect(buttonCentresFromTop(window) == [38, 38, 38])

        for size in [NSSize(width: 1200, height: 800), NSSize(width: 700, height: 460), NSSize(width: 1000, height: 620)] {
            window.setContentSize(size)
            settle(window)
            #expect(buttonCentresFromTop(window) == [38, 38, 38], "after resizing to \(size)")
        }

        // The bar moves down as the window fills the screen; the buttons follow.
        aligner.rowCenterFromTop = 58
        settle(window)
        #expect(buttonCentresFromTop(window) == [58, 58, 58])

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
        let (window, _) = makeWindow()
        defer { window.orderOut(nil) }
        let native = buttonCentresFromTop(window)
        let aligner = try #require(WindowButtonRowAligner.aligner(for: window))
        aligner.rowCenterFromTop = 50
        settle(window)
        aligner.rowCenterFromTop = nil
        window.setContentSize(NSSize(width: 950, height: 600))
        settle(window)
        #expect(buttonCentresFromTop(window) == native)
    }
}
