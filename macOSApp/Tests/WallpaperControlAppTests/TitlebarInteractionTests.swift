import AuraTerminalWallpaperCore
import AppKit
import SwiftUI
import Testing
@testable import WallpaperControlApp

/// The strip between the window's top edge and the playback panels must act as
/// one title bar: a click anywhere in it drags, and a double click zooms the
/// window and back, whether the window is small, large or filling the screen.
@MainActor
struct TitlebarInteractionTests {
    @Test func everyPointAboveThePlaybackPanelsActsAsTheTitleBarAtEverySize() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraFlow-titlebar-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let selection = WallpaperPreviewSelectionStore(selectionURL: root.appendingPathComponent("selection.json"))
        let model = AppViewModel(controller: MockNativeWallpaperController(),
            catalogProvider: MockCatalogProvider(wallpapers: []), appSupportDirectoryURL: root,
            previewSelectionStore: selection)
        let terminal = TerminalWallpaperViewModel(controller: IdleTerminalController(), previewSelectionStore: selection)
        let preview = TerminalWallpaperPreviewModel(selectionStore: selection,
            runtimeStore: .init(appSupportURL: root.appendingPathComponent("runtime")), windowIsVisible: { false })
        let window = TitlebarTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.contentViewController = NSHostingController(rootView: ContentView(viewModel: model,
            terminalWallpaperViewModel: terminal, terminalPreviewModel: preview, previewSelectionStore: selection))
        configureWindowForClientDecorations(window)
        defer { window.delegate = nil; window.contentViewController = nil; window.close() }
        #expect(model.showsPreviewSpeedControl)

        let visible = try #require(window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame)
        let origin = CGPoint(x: visible.minX + 40, y: visible.minY + 40)
        let frames = [
            NSRect(origin: origin, size: NSSize(width: 760, height: 480)),
            NSRect(origin: origin, size: NSSize(width: 1000, height: 640)),
            NSRect(origin: origin, size: NSSize(width: min(1400, visible.width - 40), height: min(900, visible.height - 40))),
            // Part way through a zoom, the panels sit between their two places.
            visible.insetBy(dx: 60, dy: 40),
            visible,
        ]
        for requested in frames {
            window.setFrame(requested, display: false)
            let themeFrame = try #require(window.contentView?.superview)
            // Wait until SwiftUI has laid the new size out and found its window.
            // The smallest size is a content size, so the window grows taller.
            for _ in 0..<100 {
                window.contentView?.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
                let top = NSPoint(x: window.frame.width / 2, y: window.frame.height - 6)
                if themeFrame.hitTest(top) is TitlebarInteractionNSView { break }
            }
            let frame = window.frame
            let titlebarHeight = window.frame.height - window.contentLayoutRect.maxY
            // Panels start lower as the window grows to fill the screen.
            let panelTop = WindowOverlayPadding.eased(zoomProgress: windowZoomProgress(frame, visibleFrame: visible)).top
            let panelWidth = WallpaperPlaybackOverlayLayout.width(available: frame.width - 48,
                includesVolume: model.showsWallpaperVolumeControl)
            let panel = NSRect(x: (frame.width - panelWidth) / 2, y: panelTop, width: panelWidth, height: 40)
            let stripBottom = max(panelTop, titlebarHeight)

            func hit(_ x: CGFloat, _ yFromTop: CGFloat) -> NSView? {
                themeFrame.hitTest(NSPoint(x: x, y: frame.height - yFromTop))
            }
            var missed: [String] = []
            // The outer 4 pt belong to the native resize edges, as in any window.
            for y in stride(from: CGFloat(5), to: stripBottom, by: 1) {
                for x in stride(from: CGFloat(6), through: frame.width - 6, by: 4) {
                    if panel.insetBy(dx: -1, dy: -1).contains(NSPoint(x: x, y: y)) { continue }
                    let view = hit(x, y)
                    if view is TitlebarInteractionNSView || view is NSButton { continue }
                    // The native resize handles in the top corners, as in any window.
                    if view === themeFrame, x < 20 || x > frame.width - 20 { continue }
                    missed.append("(\(Int(x)), \(Int(y))): \(view.map { String(describing: type(of: $0)) } ?? "nothing")")
                }
            }
            #expect(missed.isEmpty, "\(frame.size): \(missed.count) points above the panels miss the title bar, first \(missed.prefix(3))")

            // The panels are drawn above the strip and keep their own clicks.
            for x in stride(from: panel.minX + 20, through: panel.maxX - 20, by: 40) {
                #expect(!(hit(x, panel.midY) is TitlebarInteractionNSView), "\(frame.size): panel at x \(x) lost its click")
            }
            // The native window buttons stay on top.
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                let button = try #require(window.standardWindowButton(type))
                let center = themeFrame.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
                #expect(themeFrame.hitTest(center) === button, "\(frame.size): \(type) must keep its click")
            }
        }
    }

    /// The panels used to keep their small-window margins until the zoom's last
    /// frame and then jump 20 pt at the top and 30 pt at the bottom.
    @Test func panelMarginsTravelWithTheWindowThroughAZoom() {
        let visible = NSRect(x: 0, y: 70, width: 1710, height: 1038)
        let start = NSRect(x: 355, y: 270, width: 1000, height: 640)
        var previous = WindowOverlayPadding.eased(zoomProgress: windowZoomProgress(start, visibleFrame: visible))
        #expect(previous == .windowed)
        var movingSteps = 0
        for step in 1...30 {
            let t = CGFloat(step) / 30
            let frame = NSRect(x: start.minX + (visible.minX - start.minX) * t,
                               y: start.minY + (visible.minY - start.minY) * t,
                               width: start.width + (visible.width - start.width) * t,
                               height: start.height + (visible.height - start.height) * t)
            let padding = WindowOverlayPadding.eased(zoomProgress: windowZoomProgress(frame, visibleFrame: visible))
            #expect(padding.top >= previous.top && padding.bottom >= previous.bottom, "Margins only grow while zooming in")
            #expect(padding.top - previous.top <= 4 && padding.bottom - previous.bottom <= 5,
                "Step \(step) moves the panels by \(padding.top - previous.top) and \(padding.bottom - previous.bottom) pt")
            if padding != previous { movingSteps += 1 }
            previous = padding
        }
        #expect(previous == .zoomed)
        #expect(movingSteps >= 8, "The panels must move across many frames of the zoom, not only its last")
    }

    @Test func aWindowFarFromTheScreenEdgesKeepsItsWindowedMargins() {
        let visible = NSRect(x: 0, y: 70, width: 1710, height: 1038)
        #expect(windowZoomProgress(NSRect(x: 0, y: 70, width: 1000, height: 1038), visibleFrame: visible) == 0)
        #expect(windowZoomProgress(NSRect(x: 20, y: 90, width: 1400, height: 900), visibleFrame: visible) == 0)
        #expect(windowZoomProgress(visible.insetBy(dx: 1, dy: 1), visibleFrame: visible) == 1)
        #expect(WindowOverlayPadding.eased(zoomProgress: 0.5) == WindowOverlayPadding(top: 28, bottom: 39))
    }

    @Test func doubleClickZoomsAndReturnsToTheEarlierSize() throws {
        let window = try makeWindow()
        defer { window.close() }
        let visible = try #require(window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame)
        let original = window.frame

        performTitlebarDoubleClick(window, action: .zoom)
        #expect(window.frame == visible)
        performTitlebarDoubleClick(window, action: .zoom)
        #expect(window.frame == original)
    }

    @Test func doubleClickUndoesTheZoomButton() throws {
        let window = try makeWindow()
        defer { window.close() }
        let visible = try #require(window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame)
        let original = window.frame

        // The Zoom button and Window ▸ Zoom use the native zoom, not AuraFlow's.
        window.zoom(nil)
        #expect(windowFrameFillsScreen(window.frame, visibleFrame: visible))
        performTitlebarDoubleClick(window, action: .zoom)
        #expect(window.frame == original)
    }

    @Test func aWindowResizedAfterZoomingIsZoomedAgainNotSentToAnOldSize() throws {
        let window = try makeWindow()
        defer { window.close() }
        let visible = try #require(window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame)

        performTitlebarDoubleClick(window, action: .zoom)
        let resized = NSRect(x: visible.minX + 60, y: visible.minY + 60, width: 900, height: 600)
        window.setFrame(resized, display: false)
        performTitlebarDoubleClick(window, action: .zoom)
        #expect(window.frame == visible)
        performTitlebarDoubleClick(window, action: .zoom)
        #expect(window.frame == resized)
    }

    @Test func doubleClickFollowsTheSystemTitleBarSetting() throws {
        let window = try makeWindow()
        defer { window.close() }
        let original = window.frame

        performTitlebarDoubleClick(window, action: .minimize)
        #expect(window.miniaturizeRequests == 1)
        #expect(window.frame == original)
        performTitlebarDoubleClick(window, action: .none)
        #expect(window.miniaturizeRequests == 1)
        #expect(window.frame == original)
    }

    @Test(arguments: [
        ("Maximize", false, TitlebarDoubleClickAction.zoom),
        ("Fill", false, .zoom),
        ("Minimize", false, .minimize),
        ("None", false, .none),
        (nil, false, .zoom),
        (nil, true, .minimize),
        ("Maximize", true, .zoom),
    ] as [(String?, Bool, TitlebarDoubleClickAction)])
    func systemSettingChoosesTheAction(setting: String?, legacyMinimize: Bool, expected: TitlebarDoubleClickAction) {
        #expect(TitlebarDoubleClickAction.resolve(setting: setting, legacyMinimize: legacyMinimize) == expected)
    }

    private func makeWindow() throws -> TitlebarTestWindow {
        let visible = try #require(NSScreen.main?.visibleFrame)
        let window = TitlebarTestWindow(
            contentRect: NSRect(x: visible.minX + 80, y: visible.minY + 80, width: 1000, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }
}

@MainActor private final class TitlebarTestWindow: NSWindow {
    private(set) var miniaturizeRequests = 0

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place != .out { Issue.record("Never order title bar test windows on the active Desktop") }
    }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        Issue.record("Never activate title bar test windows")
    }
    override func performMiniaturize(_ sender: Any?) { miniaturizeRequests += 1 }
    override func miniaturize(_ sender: Any?) { miniaturizeRequests += 1 }
}

private final class IdleTerminalController: TerminalWallpaperControlling, @unchecked Sendable {
    private let idle = TerminalWallpaperStatus(running: false, config: .defaultConfig)
    func reconcileLockScreenIfRunning() throws {}
    func reconcileDeferredRuntimeUpdateIfRunning() throws -> Bool { false }
    func ensureCanStart() throws {}
    func status() throws -> TerminalWallpaperStatus { idle }
    func start(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func startLockScreenOnly(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func stop() throws -> TerminalWallpaperStatus { idle }
    func setPlaybackPaused(_ paused: Bool) throws -> TerminalWallpaperStatus { idle }
    func terminate() throws -> TerminalWallpaperStatus { idle }
    func restart(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func update(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func updateScaleMode(_ mode: TerminalScaleMode) throws -> TerminalWallpaperStatus { idle }
    func resize(config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func setLaunchAtLogin(_ enabled: Bool, config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
    func setPauseOnFullscreen(_ enabled: Bool, config: TerminalWallpaperConfig) throws -> TerminalWallpaperStatus { idle }
}
