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
        let sizes = buttons.map(\.frame.size)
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
            for (index, button) in buttons.enumerated() {
                let frame = hosting.convert(button.bounds, from: button)
                #expect(hosting.bounds.contains(frame))
                #expect(button.superview?.bounds.contains(button.frame) == true)
                #expect(!frame.insetBy(dx: -1, dy: -1).intersects(panel), "Native window buttons must clear the existing playback panels")
                #expect(button.frame.size == sizes[index])
                #expect(button.action == actions[index])
                #expect(button.target === targets[index])
            }
        }
        #expect(!window.isVisible)
    }

    @Test func screenChangesAndLateAppKitLayoutRestoreOnlyButtonPositions() async throws {
        let window = ChromeTestWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 760, height: 480))
        window.contentView = content
        let buttons = try buttonTypes.map { try #require(window.standardWindowButton($0)) }
        let nativeFrames = buttons.map(\.frame)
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
            try await settle(content)
            #expect(buttons.map(\.frame) == expected)
            #expect(content.frame == contentFrame)
            #expect(window.frame == windowFrame)
        }
        #expect(!window.isVisible)
    }

    private let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    private func settle(_ hosting: NSView) async throws {
        for _ in 0..<3 {
            hosting.superview?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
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
