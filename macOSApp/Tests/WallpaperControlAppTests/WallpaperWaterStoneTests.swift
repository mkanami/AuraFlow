import CoreGraphics
import Testing
@testable import AuraWallpaperCore

@Suite(.serialized)
struct WallpaperWaterStoneTests {
    /// Drops the cursor from above the surface straight down into the water
    /// at the given speed, in screen heights per second.
    private func plunge(speed: Double, fps: Double, settings: WallpaperEffectsSettings,
                        aspect: Double = 16.0/9) -> WallpaperWaterSimulation {
        var water = WallpaperWaterSimulation()
        let level = settings.waterLevel
        var y = level + 0.12
        // Stop just past the surface so only the impact, not later stirring, is compared.
        while y > level - 0.01 {
            water.advance(deltaTime: 1/fps, cursor: CGPoint(x: 0, y: y*2 - 1), settings: settings, aspect: aspect)
            y -= speed / fps
        }
        water.advance(deltaTime: 1/fps, cursor: CGPoint(x: 0, y: y*2 - 1), settings: settings, aspect: aspect)
        return water
    }

    private func peakAfter(_ seconds: Double, fps: Double, _ water: WallpaperWaterSimulation,
                           settings: WallpaperEffectsSettings) -> (peak: Double, splashes: Int, highestDrop: Double) {
        var water = water, peak = 0.0, highest = 0.0
        for _ in 0..<Int(seconds*fps) {
            water.advance(deltaTime: 1/fps, cursor: nil, settings: settings)
            peak = max(peak, water.peakDisplacement)
            highest = max(highest, water.droplets.map(\.position.y).max() ?? 0)
        }
        return (peak, water.splashCount, highest)
    }

    @Test(arguments: [30.0, 60.0, 120.0])
    func fasterPlungesHitHarderAndASlowTouchOnlyRipples(fps: Double) throws {
        let settings = WallpaperEffectsPreset.water.settings
        let touch = plunge(speed: 0.08, fps: fps, settings: settings)
        let toss = plunge(speed: 0.9, fps: fps, settings: settings)
        let throwHard = plunge(speed: 3.0, fps: fps, settings: settings)
        let touchImpact = try #require(touch.lastImpact)
        let tossImpact = try #require(toss.lastImpact)
        let hardImpact = try #require(throwHard.lastImpact)
        #expect(abs(touchImpact.speed - 0.08) < 0.02 && abs(tossImpact.speed - 0.9) < 0.1)
        #expect(abs(hardImpact.speed - 3.0) < 0.3, "Entry speed comes from the cursor's real motion")
        #expect(touchImpact.energy < 0.1 && tossImpact.energy > 0.3 && tossImpact.energy < 0.75 && hardImpact.energy == 1)
        #expect(abs(hardImpact.x - 0.5) < 0.01)

        let gentle = peakAfter(0.6, fps: fps, touch, settings: settings)
        let medium = peakAfter(0.6, fps: fps, toss, settings: settings)
        let strong = peakAfter(0.6, fps: fps, throwHard, settings: settings)
        #expect(gentle.peak > 0.001, "Even a touch must ripple the surface")
        #expect(gentle.splashes == 0, "A slow touch must not throw droplets")
        #expect(medium.peak > gentle.peak * 2 && strong.peak > medium.peak * 1.3)
        #expect(strong.splashes > medium.splashes || strong.highestDrop > medium.highestDrop)
        #expect(strong.highestDrop > medium.highestDrop && strong.highestDrop > settings.waterLevel + 0.08)
    }

    @Test func impactSpreadsOutwardAsATrainOfRingsInBothDirections() {
        var settings = WallpaperEffectsPreset.water.settings; settings.waterLevel = 0.4
        var water = plunge(speed: 2.0, fps: 60, settings: settings)
        for _ in 0..<60 { water.advance(deltaTime: 1.0/60, cursor: nil, settings: settings) }
        func crossings(_ range: Range<Int>) -> Int {
            let values = water.heights[range].filter { abs($0) > 0.0004 }
            return zip(values, values.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
        }
        let center = WallpaperWaterSimulation.sampleCount / 2
        let left = crossings(10..<center), right = crossings(center..<WallpaperWaterSimulation.sampleCount - 10)
        #expect(left >= 3 && right >= 3, "A thrown stone leaves several rings, not one travelling bump")
        #expect(abs(left - right) <= 2, "A straight drop spreads evenly to both sides")
        #expect(abs(water.heights.reduce(0, +)) < 1e-8)
    }

    @Test func cursorAppearingUnderwaterDoesNotSplash() {
        let settings = WallpaperEffectsPreset.water.settings
        var water = WallpaperWaterSimulation()
        water.advance(deltaTime: 1.0/60, cursor: CGPoint(x: 0, y: -0.9), settings: settings)
        for _ in 0..<30 { water.advance(deltaTime: 1.0/60, cursor: CGPoint(x: 0, y: -0.9), settings: settings) }
        #expect(water.lastImpact == nil && water.splashCount == 0 && water.droplets.isEmpty)
    }

    @Test func waterRisesSmoothlyToTheChosenMaximumAndDrainsBack() {
        var settings = WallpaperEffectsPreset.water.settings; settings.waterLevel = 0.2
        var water = WallpaperWaterSimulation()
        water.advance(deltaTime: 1.0/60, cursor: nil, settings: settings)
        #expect(water.fillLevel == 0.2, "A fresh tank starts at the chosen level")
        settings.waterLevel = 0.7
        var previous = 0.2, levels: [Double] = []
        for _ in 0..<(60*6) {
            water.advance(deltaTime: 1.0/60, cursor: nil, settings: settings)
            let level = water.level(settings: settings)
            #expect(level >= previous - 1e-12 && level <= 0.7 + 1e-12, "Filling never overshoots the maximum")
            #expect(level - previous <= 0.35/60 + 1e-9)
            previous = level; levels.append(level)
        }
        #expect(levels[29] < 0.5, "The water must rise, not jump")
        #expect(water.fillLevel == 0.7)
        #expect(water.uniforms(settings: settings, size: CGSize(width: 320, height: 200))[0].x == 0.7)
        settings.waterLevel = 0.3
        for _ in 0..<(60*6) { water.advance(deltaTime: 1.0/60, cursor: nil, settings: settings) }
        #expect(water.fillLevel == 0.3)
    }
}
