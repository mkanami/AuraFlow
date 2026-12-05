import AppKit
import QuartzCore
import Testing
@testable import AuraWallpaperCore

private final class EdgeArtworkProbe: @unchecked Sendable {
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var started: [WallpaperEdgeTextureSource.Key] = []
    var keys: [WallpaperEdgeTextureSource.Key] { lock.lock(); defer { lock.unlock() }; return started }
    func make(_ key: WallpaperEdgeTextureSource.Key) -> CGImage? {
        lock.lock(); started.append(key); let first = started.count == 1; lock.unlock()
        if first { _ = release.wait(timeout: .now() + 3) }
        return nil
    }
}

@Suite(.serialized) struct WallpaperEdgePerformanceTests {
    @Test @MainActor func coverageAndBrushSlidersReuseArtworkAndLightStyles() {
        let layer = WallpaperEdgeLayer()
        layer.rendersSynchronously = true
        let overlay = WallpaperEffectsOverlay()
        overlay.synchronousEdgeTexture = true
        let size = CGSize(width: 640, height: 400)
        var settings = WallpaperEffectsPreset.frost.settings
        var motion = WallpaperEffectsMotion()
        layer.render(settings: settings, size: size, scale: 1, time: 0, cursor: nil)
        overlay.render(settings: settings, motion: motion, size: size, scale: 1)
        let texture = layer.textureGeneration, style = overlay.styleGeneration, mask = layer.maskGeneration
        for value in 0...100 {
            settings.edgeCoverage = Double(value) / 100
            settings.edgeCursorSize = Double(100 - value) / 100
            motion.advance(settings: settings, cursor: nil, deltaTime: 1.0/60)
            layer.render(settings: settings, size: size, scale: 1, time: motion.elapsedTime, cursor: nil)
            overlay.render(settings: settings, motion: motion, size: size, scale: 1)
        }
        #expect(layer.textureGeneration == texture, "Dragging coverage must never rebuild the full-size artwork")
        #expect(overlay.styleGeneration == style, "Edge controls must not rebuild unrelated gradient and sparkle textures")
        #expect(layer.maskGeneration > mask)
    }

    @Test func idleFramesVisitNoCellsAndASmallBrushVisitsOnlyItsNeighborhood() {
        var field = WallpaperEdgeRecovery(size: CGSize(width: 3840, height: 2160))
        var settings = WallpaperEffectsPreset.frost.settings
        settings.edgeCursorSize = 0.1
        _ = field.advance(cursor: nil, deltaTime: 1.0/60, settings: settings)
        #expect(field.visitedCells == 0)
        for _ in 0..<30 { _ = field.advance(cursor: .zero, deltaTime: 1.0/60, settings: settings) }
        #expect(field.visitedCells < field.width * field.height / 10)
        #expect(field.opacity(at: .zero) < 0.02)
        for _ in 0..<300 { _ = field.advance(cursor: nil, deltaTime: 1.0/60, settings: settings) }
        #expect(field.opacity(at: .zero) == 1 && field.visitedCells == 0)
    }

    @Test @MainActor func artworkGenerationNeverBlocksTheUIAndKeepsOnlyTheLatestResize() async throws {
        let probe = EdgeArtworkProbe()
        let source = WallpaperEdgeTextureSource(factory: { probe.make($0) })
        defer { probe.release.signal(); source.cancel() }
        let first = WallpaperEdgeTextureSource.Key(size: CGSize(width: 600, height: 400), scale: 1, material: .frost)
        var applied: [WallpaperEdgeTextureSource.Key] = []
        let start = CACurrentMediaTime()
        source.request(first) { _ in applied.append(first) }
        #expect(CACurrentMediaTime() - start < 0.15)
        let deadline = Date().addingTimeInterval(3)
        while probe.keys.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(probe.keys == [first])
        var latest = first
        for value in 1...100 {
            let key = WallpaperEdgeTextureSource.Key(size: CGSize(width: 600 + value, height: 400), scale: 1, material: .moss)
            latest = key
            source.request(key) { _ in applied.append(key) }
        }
        #expect(probe.keys == [first] && applied.isEmpty)
        probe.release.signal()
        while source.isPreparing, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(probe.keys == [first, latest])
        #expect(applied == [latest], "An obsolete frost/size must never flash over the newest material")
    }

    @Test @MainActor func hidingASurfaceDiscardsPendingArtworkAndReusesItOnResume() async throws {
        let probe = EdgeArtworkProbe()
        let source = WallpaperEdgeTextureSource(factory: { probe.make($0) })
        defer { probe.release.signal(); source.cancel() }
        let key = WallpaperEdgeTextureSource.Key(size: CGSize(width: 600, height: 400), scale: 1, material: .frost)
        var applied = 0
        source.request(key) { _ in applied += 1 }
        source.cancel()
        probe.release.signal()
        let deadline = Date().addingTimeInterval(3)
        while source.isPreparing, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(applied == 0)
        source.request(key) { _ in applied += 1 }
        #expect(applied == 1 && probe.keys.count == 1 && !source.isPreparing)
    }
}
