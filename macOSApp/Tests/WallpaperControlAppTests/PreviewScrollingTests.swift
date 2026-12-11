import AppKit
import AVFoundation
import Combine
import SwiftUI
import Testing
@testable import AuraWallpaperCore
@testable import WallpaperControlApp

@Test @MainActor func previewRenderingGateCoalescesWindowDragUpdates() {
    let gate = PreviewRenderingActivity()
    var changes: [Bool] = []
    let subscription = gate.changes.sink { changes.append($0) }
    defer { subscription.cancel() }
    for _ in 0..<1_000 { gate.set(.windowDrag, active: true) }
    #expect(gate.isSuspended && changes == [true])
    for _ in 0..<1_000 { gate.set(.windowDrag, active: false) }
    #expect(!gate.isSuspended && changes == [true, false])
}

@Test @MainActor func previewScrollingKeepsVideoMusicAndEffectsMoving() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = try await silentMusicMovie(in: root)
    let controller = MockNativeWallpaperController()
    let audio = WallpaperPreviewAudioPlayback(systemAllowsPlayback: { true },
        applicationIsActive: { true }, automaticallyMonitor: false)
    defer { audio.stop() }
    let model = AppViewModel(controller: controller, appSupportDirectoryURL: root, previewAudioPlayback: audio)
    _ = model.stageCatalogWallpaperForPreview(CatalogWallpaper(id: "scroll-live", title: "Scroll live",
        category: "Anime", attribution: "fixture", previewImageURL: nil, sourcePageURL: nil,
        sources: [], hasMusic: true), localURL: source)
    model.setPreviewWindowVisible(true)
    model.updateVolume(0.4, immediately: true)
    let player = try #require(model.previewPlayer)
    let deadline = Date().addingTimeInterval(5)
    while (audio.playback.time ?? 0) < 0.1 || player.currentTime().seconds < 0.1 {
        try #require(Date() < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }

    let window = ScrollPreviewTestWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
        styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let scroll = NSScrollView(frame: window.contentView!.bounds)
    window.contentView = scroll
    let coordinator = WindowAccessor.Coordinator()
    coordinator.attachIfNeeded(window, onInteractionStart: { _ in model.suspendPreviewRenderingForWindowDrag() },
        onInteractionEnd: model.resumePreviewRenderingAfterWindowDrag)
    defer { coordinator.detach(); window.contentView = nil }

    let effects = WallpaperEffectsView(content: NSView(frame: scroll.bounds), store: nil, isPreview: true)
    effects.update(settings: WallpaperEffectsPreset.sunlight.settings)
    let effectsCoordinator = WallpaperEffectsPreview<EmptyView>.Coordinator()
    effectsCoordinator.attach(effects, activity: model.previewRenderingActivity)
    effects.applyActivity(WallpaperEffectsActivity())
    let beforeFrames = effects.status.renderedFrames
    let beforeVideo = player.currentTime().seconds, beforeAudio = audio.playback.time ?? 0
    let center = NotificationCenter.default
    center.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    for _ in 0..<30 {
        center.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        effects.renderFrame(deltaTime: 1.0/60, cursor: .zero)
        try await Task.sleep(for: .milliseconds(10))
    }
    center.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    #expect(!model.previewRenderingActivity.isSuspended && player.rate > 0)
    #expect(player.currentTime().seconds > beforeVideo)
    #expect((audio.playback.time ?? 0) > beforeAudio)
    #expect(effects.isAnimating && effects.status.renderedFrames > beforeFrames)
    #expect(!window.isVisible && controller.startCallCount == 0 && controller.lockCallCount == 0)
}

/// Zooming or resizing the window used to freeze the effects like a drag, so
/// the garland and glow kept the small window's geometry until it ended.
@Test @MainActor func previewEffectsFollowTheWindowWhileItZoomsButHoldStillWhileItMoves() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let model = AppViewModel(controller: MockNativeWallpaperController(), appSupportDirectoryURL: root)
    let window = ScrollPreviewTestWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 500),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let coordinator = WindowAccessor.Coordinator()
    coordinator.attachIfNeeded(window, onInteractionStart: model.suspendPreviewRenderingForWindowInteraction(resizing:),
        onInteractionEnd: model.resumePreviewRenderingAfterWindowDrag)
    defer { coordinator.detach(); window.close() }

    var settings = WallpaperEffectsPreset.sunlight.settings
    settings.lightsEnabled = true
    settings.lightsBrightness = 1
    let effects = WallpaperEffectsView(content: NSView(frame: CGRect(x: 0, y: 0, width: 800, height: 500)),
        store: nil, isPreview: true)
    effects.frame = CGRect(x: 0, y: 0, width: 800, height: 500)
    effects.update(settings: settings)
    let effectsCoordinator = WallpaperEffectsPreview<EmptyView>.Coordinator()
    effectsCoordinator.attach(effects, activity: model.previewRenderingActivity)
    effects.applyActivity(WallpaperEffectsActivity())
    effects.renderFrame(deltaTime: 1.0/60, cursor: .zero)
    let lights = try #require(effects.layer.flatMap { firstLayer(named: "lights", in: $0) })
    let glow = try #require(effects.layer.flatMap { firstLayer(named: "glow", in: $0) }?.superlayer)
    #expect(lights.frame.size == CGSize(width: 800, height: 500) && glow.frame.size == lights.frame.size)

    func resize(to size: CGSize) {
        effects.setFrameSize(size)
        effects.needsLayout = true
        effects.layoutSubtreeIfNeeded()
    }
    let center = NotificationCenter.default

    // Zoom: macOS reports it as a live resize, from the first frame to the last.
    center.post(name: NSWindow.willStartLiveResizeNotification, object: window)
    #expect(model.previewRenderingActivity.isSuspended, "The video preview still pauses while the window zooms")
    let before = effects.status.renderedFrames
    for step in 1...10 {
        resize(to: CGSize(width: 800 + 80 * step, height: 500 + 50 * step))
        #expect(lights.frame.size == effects.bounds.size && glow.frame.size == effects.bounds.size,
            "Step \(step): the garland and glow must follow the window, not keep its earlier size")
        effects.renderFrame(deltaTime: 1.0/60, cursor: .zero)
    }
    #expect(effects.isAnimating && effects.status.renderedFrames > before && effects.status.pauseReason == nil)
    center.post(name: NSWindow.didEndLiveResizeNotification, object: window)
    #expect(!model.previewRenderingActivity.isSuspended)
    #expect(lights.frame.size == CGSize(width: 1600, height: 1000))

    // Moving keeps the size, so holding the composed frame stays cheap and correct.
    center.post(name: NSWindow.willMoveNotification, object: window)
    #expect(model.previewRenderingActivity.freezesEffects && effects.status.pauseReason == "interaction")
    let held = effects.status.renderedFrames
    effects.renderFrame(deltaTime: 1.0/60, cursor: .zero)
    #expect(effects.status.renderedFrames == held)
    center.post(name: NSWindow.didMoveNotification, object: window)
    let deadline = Date().addingTimeInterval(2)
    while model.previewRenderingActivity.isSuspended, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!model.previewRenderingActivity.isSuspended && !model.previewRenderingActivity.freezesEffects)
    #expect(!window.isVisible)
}

private func firstLayer(named name: String, in layer: CALayer) -> CALayer? {
    if layer.name == name { return layer }
    for sublayer in layer.sublayers ?? [] { if let found = firstLayer(named: name, in: sublayer) { return found } }
    return nil
}

@MainActor private final class ScrollPreviewTestWindow: NSWindow {
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place != .out { Issue.record("Never order a test window on the active Desktop") }
    }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        Issue.record("Never activate a test window on the active Desktop")
    }
}
