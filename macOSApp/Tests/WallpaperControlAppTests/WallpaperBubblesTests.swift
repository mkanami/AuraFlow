import CoreGraphics
import QuartzCore
import Testing
@testable import AuraWallpaperCore

@Suite(.serialized)
struct WallpaperBubblesTests {
    private let size = CGSize(width: 960, height: 600)

    @Test(arguments: [30.0, 60.0]) @MainActor
    func bubblesRiseFromABoundedPoolWithoutRedrawing(fps: Double) {
        let layer = WallpaperBubblesLayer()
        var settings = WallpaperEffectsPreset.bubbles.settings
        settings.bubblesAmount = 1
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for frame in 0..<Int(fps) { layer.render(settings: settings, size: size, time: Double(frame) / fps, cursor: nil) }
        let start = layer.visibleBubbles
        #expect(start.count > 10, "Bubbles must fill the screen right after the effect starts")
        let generation = layer.textureGeneration
        layer.render(settings: settings, size: size, time: 1 + 1 / fps, cursor: nil)
        let next = layer.visibleBubbles
        #expect(zip(start, next).filter { $1.center.y > $0.center.y }.count > start.count / 2)
        for frame in 0..<Int(fps * 60) {
            settings.bubblesSize = Double(frame % 100) / 100
            settings.bubblesSpeed = Double(frame % 70) / 70
            layer.render(settings: settings, size: size, time: 2 + Double(frame) / fps, cursor: nil)
            #expect(layer.visibleBubbles.count <= WallpaperBubblesLayer.maximumBubbles)
        }
        #expect(!layer.visibleBubbles.isEmpty, "Bubbles that leave the top must come back from below")
        #expect(layer.textureGeneration == generation)
        #expect((layer.sublayers?.count ?? 0) <= WallpaperBubblesLayer.maximumBubbles * 2 + WallpaperBubblesLayer.maximumDroplets)
        settings.bubblesAmount = 0
        layer.render(settings: settings, size: size, time: 90, cursor: nil)
        #expect(layer.isHidden && layer.visibleBubbles.isEmpty)
    }

    @Test @MainActor func aFlickPopsABubbleWhileASlowCursorOnlyNudgesIt() throws {
        func run(flick: Bool, reacts: Bool = true) throws -> (popped: Int, droplets: Int) {
            let layer = WallpaperBubblesLayer()
            var settings = WallpaperEffectsPreset.bubbles.settings
            settings.bubblesSize = 1; settings.reactsToCursor = reacts
            CATransaction.begin(); CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            for frame in 0..<60 { layer.render(settings: settings, size: size, time: Double(frame) / 60, cursor: nil) }
            let target = try #require(layer.visibleBubbles.first)
            for step in 0..<6 {
                let x = flick ? target.center.x + Double(step - 3) * 60 : target.center.x + Double(step) * 0.5
                let cursor = CGPoint(x: x / size.width * 2 - 1, y: target.center.y / size.height * 2 - 1)
                layer.render(settings: settings, size: size, time: 1 + Double(step) / 60, cursor: cursor)
            }
            return (layer.poppedCount, layer.activeDropletCount)
        }
        let flicked = try run(flick: true)
        #expect(flicked.popped > 0 && flicked.droplets > 0 && flicked.droplets <= WallpaperBubblesLayer.maximumDroplets)
        #expect(try run(flick: false).popped == 0)
        #expect(try run(flick: true, reacts: false).popped == 0)
    }

    @Test @MainActor func lockingOrResizingLeavesNoStaleBubblesBehind() {
        let layer = WallpaperBubblesLayer()
        let settings = WallpaperEffectsPreset.bubbles.settings
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for frame in 0..<90 { layer.render(settings: settings, size: size, time: Double(frame) / 60, cursor: CGPoint(x: sin(Double(frame)), y: 0)) }
        layer.stop()
        #expect(layer.visibleBubbles.isEmpty && layer.activeDropletCount == 0)
        let small = CGSize(width: 300, height: 400)
        for frame in 0..<60 { layer.render(settings: settings, size: small, time: 10 + Double(frame) / 60, cursor: nil) }
        #expect(!layer.visibleBubbles.isEmpty)
        #expect(layer.visibleBubbles.allSatisfy { $0.center.x > -60 && $0.center.x < 360 && $0.center.y < 460 })
    }
}
