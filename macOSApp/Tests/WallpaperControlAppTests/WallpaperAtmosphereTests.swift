import AppKit
import CoreImage
import CoreVideo
import QuartzCore
import Testing
@testable import AuraWallpaperCore

@Suite(.serialized)
struct WallpaperAtmosphereTests {
    @Test func presetsReplaceTheOldMaterialsAndKeepFrostIdentical() throws {
        #expect(WallpaperEffectsPreset.allCases.map(\.title) == ["Frost", "Garland", "Water", "Bubbles"])
        var frost = WallpaperEffectsSettings()
        frost.enabled = true; frost.parallaxEnabled = false; frost.glowEnabled = false; frost.edgeEffectEnabled = true
        #expect(WallpaperEffectsPreset.frost.settings == frost)
        for preset in WallpaperEffectsPreset.allCases where preset != .frost {
            let settings = preset.settings
            #expect(settings.hasAnimatedEffects && !settings.edgeEffectEnabled)
            #expect(!settings.flareEnabled && !settings.sparkleEnabled && !settings.blurEnabled && !settings.bloomEnabled)
        }
        for (old, replacement) in [("embers", WallpaperAtmosphere.sunlight), ("moss", .fireflies)] {
            let bytes = Data("{\"enabled\":true,\"edgeEffectEnabled\":true,\"edgeMaterial\":\"\(old)\"}".utf8)
            let migrated = try JSONDecoder().decode(WallpaperEffectsSettings.self, from: bytes)
            #expect(migrated.atmosphere == replacement && !migrated.edgeEffectEnabled)
            #expect(try JSONDecoder().decode(WallpaperEffectsSettings.self, from: JSONEncoder().encode(migrated)) == migrated)
        }
        let inactive = try JSONDecoder().decode(WallpaperEffectsSettings.self,
            from: Data(#"{"edgeEffectEnabled":false,"edgeMaterial":"moss"}"#.utf8))
        #expect(inactive.atmosphere == .none && inactive.edgeMaterial == .frost)
        let future = try JSONDecoder().decode(WallpaperEffectsSettings.self,
            from: Data(#"{"atmosphere":"future","atmosphereIntensity":99}"#.utf8))
        #expect(future.atmosphere == .none && future.atmosphereIntensity == 1)
        var invalid = frost; invalid.atmosphereIntensity = .nan
        #expect(invalid.normalized().atmosphereIntensity == frost.atmosphereIntensity)
    }

    @Test(arguments: [WallpaperAtmosphere.aurora, .sunlight, .fireflies, .mist]) @MainActor
    func motionAndLiveAdjustmentsReuseSmallTextures(style: WallpaperAtmosphere) throws {
        let layer = WallpaperAtmosphereLayer()
        var settings = WallpaperEffectsPreset.aurora.settings
        settings.atmosphere = style
        var motion = WallpaperEffectsMotion()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer.render(settings: settings, motion: motion, size: CGSize(width: 960, height: 600))
        let generation = layer.textureGeneration
        let first = try #require(layer.sublayers?.first)
        let position = first.position
        for frame in 0..<120 {
            settings.atmosphereIntensity = Double(frame) / 120
            motion.advance(settings: settings, cursor: CGPoint(x: 0.8, y: -0.5), deltaTime: 1.0/60)
            layer.render(settings: settings, motion: motion, size: CGSize(width: 960, height: 600))
        }
        #expect(first.position != position && layer.textureGeneration == generation)
        #expect((layer.sublayers?.count ?? 100) <= 28)
        let image = try #require(first.contents) as! CGImage
        #expect(image.width <= 256 && image.height <= 128)
        layer.render(settings: settings, motion: motion, size: CGSize(width: 400, height: 700))
        #expect(layer.textureGeneration == generation, "Resizing must stretch cached soft textures")
        settings.atmosphere = style == .aurora ? .mist : .aurora
        layer.render(settings: settings, motion: motion, size: CGSize(width: 400, height: 700))
        settings.atmosphere = style
        let cached = layer.textureGeneration
        layer.render(settings: settings, motion: motion, size: CGSize(width: 960, height: 600))
        #expect(layer.textureGeneration == cached, "Returning to a preset must reuse its sprites")
        settings.atmosphereIntensity = 0
        layer.render(settings: settings, motion: motion, size: CGSize(width: 960, height: 600))
        #expect(layer.isHidden)
        settings.atmosphereIntensity = 0.5; settings.enabled = false
        layer.render(settings: settings, motion: motion, size: CGSize(width: 960, height: 600))
        #expect(layer.isHidden)
    }

    @Test(arguments: [WallpaperEffectsPreset.aurora, .sunlight, .fireflies, .mist, .drizzle, .lights, .bubbles, .water]) @MainActor
    func nativeFramesContainTheNewEffectsWithoutACursorOrWindow(preset: WallpaperEffectsPreset) throws {
        let size = CGSize(width: 320, height: 200)
        let input = CIImage(color: CIColor(red: 0.08, green: 0.12, blue: 0.20))
            .cropped(to: CGRect(origin: .zero, size: size))
        var pixel: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
        try #require(CVPixelBufferCreate(nil, 320, 200, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixel) == kCVReturnSuccess)
        let buffer = try #require(pixel)
        try WallpaperEffectsFrameRenderer(size: size, settings: WallpaperEffectsSettings())
            .render(image: input, into: buffer, deltaTime: 1.0/30, scaleMode: .fill)
        let before = bytes(buffer)
        let renderer = try WallpaperEffectsFrameRenderer(size: size, settings: preset.settings)
        for _ in 0..<10 { try renderer.render(image: input, into: buffer, deltaTime: 1.0/30, scaleMode: .fill) }
        #expect(zip(before, bytes(buffer)).filter { abs(Int($0) - Int($1)) > 2 }.count > 40)
    }

    @Test(arguments: [WallpaperEffectsPreset.aurora, .sunlight, .fireflies, .mist, .drizzle, .lights, .bubbles, .water], [false, true]) @MainActor
    func newEffectsUseTheSharedManualIdleAndSleepPolicy(preset: WallpaperEffectsPreset, automatic: Bool) {
        let view = WallpaperEffectsView(content: NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 250)), store: nil)
        view.update(settings: preset.settings)
        var activity = WallpaperEffectsActivity()
        view.applyActivity(activity)
        #expect(view.isAnimating)
        if automatic {
            activity.screenSaverActive = true; view.applyActivity(activity)
            #expect(!view.isAnimating && activity.sessionLocked == false)
        }
        activity.screenSaverActive = false
        for lock in [true, nil] as [Bool?] {
            activity.sessionLocked = lock; view.applyActivity(activity)
            #expect(!view.isAnimating)
        }
        activity.sleeping = true; view.applyActivity(activity)
        activity.sleeping = false; view.applyActivity(activity)
        #expect(!view.isAnimating)
        activity.sessionLocked = false; view.applyActivity(activity)
        #expect(view.isAnimating && view.window == nil)
    }

    private func bytes(_ buffer: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return Array(UnsafeBufferPointer(start: CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self),
            count: CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer)))
    }
}
