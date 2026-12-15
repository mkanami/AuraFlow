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

    /// The melt runs on the main thread next to scrolling. A pass of the cursor
    /// over a frozen preview once took 12 of the 16 ms a display frame has.
    @Test @MainActor func meltingLeavesTheMainThreadFreeForScrolling() {
        let layer = WallpaperEdgeLayer()
        var settings = WallpaperEffectsPreset.frost.settings
        settings.edgeCoverage = 1; settings.edgeCursorSize = 0.6
        let size = CGSize(width: 1280, height: 800)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { layer.stop(); CATransaction.commit() }
        var costs: [Double] = []
        for frame in 0..<180 {
            let angle = Double(frame) / 24
            let start = CACurrentMediaTime()
            layer.render(settings: settings, size: size, scale: 2, time: Double(frame) / 60,
                cursor: CGPoint(x: sin(angle) * 0.8, y: cos(angle * 0.8) * 0.8))
            if frame > 60 { costs.append(CACurrentMediaTime() - start) }
        }
        #expect(layer.maskGeneration > 100, "Ice must follow a moving cursor on every frame")
        // Unoptimized test builds take about 0.5 ms; leave room for a busy machine.
        #expect(costs.sorted()[costs.count / 2] < 0.004)
    }

    @Test func bareWallpaperNeverMeltsOrUploadsAMask() {
        var field = WallpaperEdgeRecovery(size: CGSize(width: 1280, height: 800))
        let settings = WallpaperEffectsPreset.frost.settings
        var coverage = [UInt8](repeating: 0, count: field.width * field.height)
        for column in 0..<field.width { coverage[column] = 255 } // Ice on the top row only.
        field.setCoverage(coverage)
        for _ in 0..<60 {
            let melted = field.advance(cursor: CGPoint(x: 0, y: -0.2), deltaTime: 1.0/60, settings: settings)
            #expect(!melted, "A cursor over clear wallpaper has no ice to melt")
        }
        var changed = false
        for _ in 0..<30 { changed = field.advance(cursor: CGPoint(x: 0, y: 0.99), deltaTime: 1.0/60, settings: settings) || changed }
        #expect(changed && field.opacity(at: CGPoint(x: 0, y: 0.999)) < 0.05)
    }

    @Test @MainActor func refreezingIceUpdatesAtHalfRateAndStillFinishes() {
        let layer = WallpaperEdgeLayer()
        var settings = WallpaperEffectsPreset.frost.settings
        settings.edgeCoverage = 1; settings.edgeRecovery = 1
        let size = CGSize(width: 1280, height: 800)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { layer.stop(); CATransaction.commit() }
        var frame = 0
        func run(_ count: Int, cursor: CGPoint?) -> Int {
            let before = layer.maskGeneration
            for _ in 0..<count {
                layer.render(settings: settings, size: size, scale: 2, time: Double(frame) / 60, cursor: cursor)
                frame += 1
            }
            return layer.maskGeneration - before
        }
        _ = run(1, cursor: nil)
        #expect(run(40, cursor: .zero) > 4)
        let refreezing = run(40, cursor: nil)
        #expect(refreezing >= 10 && refreezing <= 22)
        _ = run(240, cursor: nil)
        #expect(run(120, cursor: nil) == 0, "Solid ice must stop uploading masks")
    }

    @Test @MainActor func artworkGenerationNeverBlocksTheUIAndKeepsOnlyTheLatestResize() async throws {
        let probe = EdgeArtworkProbe()
        let source = WallpaperEdgeTextureSource(queue: DispatchQueue(label: "edge-artwork-test"), factory: { probe.make($0) })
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
        let source = WallpaperEdgeTextureSource(queue: DispatchQueue(label: "edge-artwork-test"), factory: { probe.make($0) })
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
