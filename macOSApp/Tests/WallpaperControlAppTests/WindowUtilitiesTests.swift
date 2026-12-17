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
    @Test func smallerPlaybackPanelsClearNativeButtonsAcrossWindowSizes() async throws {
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
                     NSSize(width: 800, height: 600), NSSize(width: 1100, height: 700),
                     NSSize(width: 760, height: 512),
                     NSSize(width: 1920, height: 1080), NSSize(width: 760, height: 480)] {
            window.setContentSize(size)
            try await settle(hosting)
            let panel = try #require(state.frame)
            let expectedWidth = WallpaperPlaybackOverlayLayout.width(
                available: size.width - 48, includesVolume: model.showsWallpaperVolumeControl)
            #expect(abs(panel.width - expectedWidth) < 0.5)
            #expect(abs(panel.minX - (hosting.bounds.width - expectedWidth) / 2) < 0.5)
            #expect(abs(panel.minY - 18) < 0.5)
            #expect(abs(panel.height - 40) < 0.5)
            for (index, button) in buttons.enumerated() {
                let frame = hosting.convert(button.bounds, from: button)
                let native = nativeFrames[index]
                #expect(hosting.bounds.contains(frame))
                #expect(button.superview?.bounds.contains(button.frame) == true)
                #expect(!frame.insetBy(dx: -8, dy: -8).intersects(panel), "Native window buttons must clear the existing playback panels")
                // Inset from the corner with the native pitch between buttons.
                let expectedMinX = WindowButtonRowMetrics.closeLeading + native.minX - nativeFrames[0].minX
                let centerFromTop = hosting.isFlipped ? frame.midY : hosting.bounds.height - frame.midY
                #expect(abs(frame.minX - expectedMinX) < 0.01)
                #expect(abs(centerFromTop - WindowButtonRowMetrics.centerFromTop) < 0.01)
                #expect(abs(frame.width - native.width) < 0.01)
                #expect(abs(frame.height - native.height) < 0.01)
                expectMatchingBounds(button.bounds, nativeBounds[index])
                #expect(button.action == actions[index])
                #expect(button.target === targets[index])
            }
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

struct PlaybackPanelLayoutTests {
    @Test(arguments: [true, false])
    func compactPanelsKeepWindowControlSpace(includesVolume: Bool) {
        var previous: CGFloat = 0
        for windowWidth in stride(from: CGFloat(760), through: 1920, by: 1) {
            let width = WallpaperPlaybackOverlayLayout.width(available: windowWidth - 48, includesVolume: includesVolume)
            #expect(width >= previous)
            #expect(width <= (includesVolume ? 940 : 680))
            #expect((windowWidth - width) / 2 >= WallpaperPlaybackOverlayLayout.minimumEdgeInset)
            // Clear of the window buttons wherever the window is wide enough
            // for the audio panel to keep its full controls.
            if !includesVolume || windowWidth >= 840 {
                #expect((windowWidth - width) / 2 >= WallpaperPlaybackOverlayLayout.buttonClearance, "at \(windowWidth)")
            }
            // The narrower audio panel must still leave room for its slider,
            // label, mute button and percentage at the minimum window size.
            if includesVolume { #expect((width - 12) * 0.43 >= 250) }
            previous = width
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
