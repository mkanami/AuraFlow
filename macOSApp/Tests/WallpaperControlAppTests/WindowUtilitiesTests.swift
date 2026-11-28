import Testing
import AppKit
import SwiftUI
@testable import WallpaperControlApp

@MainActor
@Test func configureWindowForClientSideDecoration() {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
        styleMask: [.titled, .closable, .resizable, .miniaturizable],
        backing: .buffered,
        defer: false
    )

    configureWindowForClientDecorations(window)
    defer { window.delegate = nil; window.close() }

    #expect(window.titleVisibility == .hidden)
    #expect(window.styleMask.contains(.fullSizeContentView))
    #expect(window.isOpaque == true)
    #expect(window.backgroundColor == .black)
    #expect(window.animationBehavior == .none)
    #expect((window.standardWindowButton(.closeButton)?.isHidden ?? true) == false)
    #expect((window.standardWindowButton(.miniaturizeButton)?.isHidden ?? true) == false)
    #expect((window.standardWindowButton(.zoomButton)?.isHidden ?? true) == false)
}

@Suite(.serialized) @MainActor
struct WindowChromeLayoutTests {
    @Test func buttonsLeavePlaybackPanelsUnchangedAcrossWindowSizes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraFlow-window-chrome-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = AppViewModel(controller: MockNativeWallpaperController(),
            catalogProvider: MockCatalogProvider(wallpapers: []), appSupportDirectoryURL: root)
        let state = ChromePanelFrame()
        let hosting = NSHostingView(rootView: ChromePlaybackFixture(model: model, state: state))
        hosting.sizingOptions = []
        let window = ChromeTestWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        let buttons = try buttonTypes.map { try #require(window.standardWindowButton($0)) }
        let nativeFrames = buttons.map { hosting.convert($0.bounds, from: $0) }
        let nativeBounds = buttons.map(\.bounds)
        let actions = buttons.map(\.action)
        let targets = buttons.map(\.target)
        configureWindowForClientDecorations(window)
        defer { window.delegate = nil; window.contentView = nil; window.close() }

        for size in [NSSize(width: 1440, height: 900), NSSize(width: 760, height: 480),
                     NSSize(width: 1100, height: 700), NSSize(width: 760, height: 512),
                     NSSize(width: 1920, height: 1080), NSSize(width: 760, height: 480)] {
            window.setContentSize(size)
            try await settle(hosting)
            let panel = try #require(state.frame)
            let expectedWidth: CGFloat = size.width == 760 ? 704 : 1000
            #expect(abs(panel.width - expectedWidth) < 0.5)
            #expect(abs(panel.minX - (hosting.bounds.width - expectedWidth) / 2) < 0.5)
            #expect(abs(panel.minY - 18) < 0.5)
            #expect(abs(panel.height - 44) < 0.5)
            let scale = hosting.convert(buttons[0].bounds, from: buttons[0]).width / nativeFrames[0].width
            #expect(scale > 0 && scale <= 1)
            if size.width >= 1440 { #expect(abs(scale - 1) < 0.001) }
            if size.width == 760 { #expect(scale < 1) }
            for (index, button) in buttons.enumerated() {
                let frame = hosting.convert(button.bounds, from: button)
                let native = nativeFrames[index]
                #expect(hosting.bounds.contains(frame))
                #expect(button.superview?.bounds.contains(button.frame) == true)
                #expect(!frame.insetBy(dx: -1, dy: -1).intersects(panel), "Native window buttons must clear the existing playback panels")
                #expect(abs(frame.minX - native.minX * scale) < 0.01)
                #expect(abs(frame.minY - native.minY * scale) < 0.01)
                #expect(abs(frame.width - native.width * scale) < 0.01)
                #expect(abs(frame.height - native.height * scale) < 0.01)
                expectMatchingBounds(button.bounds, nativeBounds[index])
                #expect(button.action == actions[index])
                #expect(button.target === targets[index])
            }
        }
        #expect(!window.isVisible)
    }

    @Test func screenChangesAndLateAppKitLayoutRestoreProportionalButtons() async throws {
        let window = ChromeTestWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 760, height: 480))
        window.contentView = content
        let buttons = try buttonTypes.map { try #require(window.standardWindowButton($0)) }
        let nativeFrames = buttons.map(\.frame)
        let nativeBounds = buttons.map(\.bounds)
        configureWindowForClientDecorations(window)
        defer { window.delegate = nil; window.contentView = nil; window.close() }
        try await settle(content)
        let expected = buttons.map(\.frame)
        let contentFrame = content.frame
        let windowFrame = window.frame
        let delegate = try #require(window.delegate)

        let callbacks: [(Notification.Name, (Notification) -> Void)] = [
            (NSWindow.didResizeNotification, { delegate.windowDidResize?($0) }),
            (NSWindow.didChangeScreenNotification, { delegate.windowDidChangeScreen?($0) }),
            (NSWindow.didChangeBackingPropertiesNotification, { delegate.windowDidChangeBackingProperties?($0) }),
            (NSWindow.didExitFullScreenNotification, { delegate.windowDidExitFullScreen?($0) }),
        ]
        for (name, callback) in callbacks {
            for (button, native) in zip(buttons, nativeFrames) { button.frame = native }
            callback(Notification(name: name, object: window))
            // Reproduce a system titlebar layout after the notification, before
            // the coalesced correction gets its turn on the main queue.
            for (button, native) in zip(buttons, nativeFrames) { button.frame = native }
            try await settle(content)
            #expect(buttons.map(\.frame) == expected)
            #expect(content.frame == contentFrame)
            #expect(window.frame == windowFrame)
        }
        for (button, native) in zip(buttons, nativeFrames) { button.frame = native }
        applyStandardWindowButtonAppearance(for: window)
        try await settle(content)
        #expect(buttons.map(\.frame) == expected)
        // Native activation/display can run even later, with no new window
        // resize, screen, or focus notification. This reproduces the live bug.
        for _ in 0..<3 {
            for (button, native) in zip(buttons, nativeFrames) { button.frame = native }
            for button in buttons { button.bounds = NSRect(origin: .zero, size: button.frame.size) }
            try await settle(content)
            #expect(buttons.map(\.frame) == expected)
            for (button, native) in zip(buttons, nativeBounds) { expectMatchingBounds(button.bounds, native) }
            #expect(content.frame == contentFrame)
            #expect(window.frame == windowFrame)
        }
        #expect(!window.isVisible)
    }

    private let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    private func expectMatchingBounds(_ actual: CGRect, _ expected: CGRect) {
        #expect(abs(actual.minX - expected.minX) < 0.001)
        #expect(abs(actual.minY - expected.minY) < 0.001)
        #expect(abs(actual.width - expected.width) < 0.001)
        #expect(abs(actual.height - expected.height) < 0.001)
    }

    private func settle(_ hosting: NSView) async throws {
        for _ in 0..<3 {
            hosting.superview?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
    }
}

struct WindowButtonProportionalLayoutTests {
    private let native = [CGRect(x: 9, y: 9, width: 14, height: 14),
                          CGRect(x: 32, y: 9, width: 14, height: 14),
                          CGRect(x: 55, y: 9, width: 14, height: 14)]

    @Test func groupGrowsContinuouslyToNativeSizeWithoutTouchingPlayback() {
        var previous: CGFloat = 0
        for width in stride(from: CGFloat(760), through: 1500, by: 1) {
            let panelWidth = WallpaperPlaybackOverlayLayout.width(available: width - 48, includesVolume: true)
            let panel = CGRect(x: (width - panelWidth) / 2, y: 18, width: panelWidth, height: 44)
            let scale = WindowButtonLayout.scale(nativeFrames: native, playbackFrame: panel)
            #expect(scale >= previous && scale <= 1)
            if previous > 0 { #expect(scale - previous < 0.01) }
            let frames = native.map { WindowButtonLayout.frame(native: $0, scale: scale) }
            for (frame, original) in zip(frames, native) {
                #expect(abs(frame.width - frame.height) < 0.001)
                #expect(abs(frame.minY / frame.height - original.minY / original.height) < 0.001)
                #expect(!frame.insetBy(dx: -1.99, dy: -1.99).intersects(panel))
            }
            let nativeGap = native[1].minX - native[0].maxX
            #expect(abs((frames[1].minX - frames[0].maxX) - nativeGap * scale) < 0.001)
            if width == 760 { #expect(scale < 1 && scale > 0.65) }
            if width >= 1200 { #expect(frames == native) }
            previous = scale
        }
    }
}

@MainActor private final class ChromePanelFrame { var frame: CGRect? }

private struct ChromePanelFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) { value = nextValue() ?? value }
}

private struct ChromePlaybackFixture: View {
    let model: AppViewModel
    let state: ChromePanelFrame

    var body: some View {
        GeometryReader { proxy in
            Color.clear.overlay(alignment: .top) {
                WallpaperPlaybackOverlay(viewModel: model, isAdjustingSpeed: .constant(false),
                    availableWidth: max(0, proxy.size.width - 48))
                    .background(GeometryReader { panel in
                        Color.clear.preference(key: ChromePanelFrameKey.self,
                            value: panel.frame(in: .named("window-chrome")))
                    })
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 18)
            }
        }
        .coordinateSpace(name: "window-chrome")
        .onPreferenceChange(ChromePanelFrameKey.self) { state.frame = $0 }
        .ignoresSafeArea()
    }
}

@MainActor private final class ChromeTestWindow: NSWindow {
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place != .out { Issue.record("Never order window-chrome test windows on the active Desktop") }
    }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        Issue.record("Never activate window-chrome test windows")
    }
}
