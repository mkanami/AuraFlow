import AppKit
import CoreImage
import Metal
import QuartzCore
import Testing
@testable import AuraWallpaperCore

@Suite(.serialized)
struct WallpaperSandWaterTests {
    @Test(arguments: [30.0, 60.0])
    func onlyAnUnderwaterCursorCreatesBoundedRipples(fps: Double) {
        var settings = WallpaperEffectsPreset.water.settings
        var water = WallpaperWaterSimulation()
        for i in 0..<Int(fps) {
            water.advance(deltaTime: 1/fps, cursor: CGPoint(x: sin(Double(i)), y: 0.6), settings: settings)
        }
        #expect(water.emitted == 0 && water.ripples.isEmpty)
        for i in 0..<Int(fps * 5) {
            water.advance(deltaTime: 1/fps, cursor: CGPoint(x: sin(Double(i)/fps * 4) * 0.8, y: -0.75), settings: settings)
        }
        #expect(water.emitted > 10 && water.ripples.count <= 16)
        let emitted = water.emitted
        for _ in 0..<Int(fps * 4) { water.advance(deltaTime: 1/fps, cursor: CGPoint(x: 0, y: 0.95), settings: settings) }
        #expect(water.emitted == emitted && water.ripples.isEmpty)
        settings.reactsToCursor = false
        water.advance(deltaTime: 1/fps, cursor: CGPoint(x: 0, y: -0.8), settings: settings)
        #expect(water.ripples.isEmpty)
        settings.reactsToCursor = true; settings.waterLevel = 0
        water.advance(deltaTime: 1/fps, cursor: CGPoint(x: 0, y: -1), settings: settings)
        #expect(water.ripples.isEmpty)
        settings.waterLevel = 1
        water.advance(deltaTime: 1/fps, cursor: CGPoint(x: 0, y: 0.8), settings: settings)
        #expect(water.ripples.count == 1)
    }

    @Test func controlsRoundTripAndOlderFilesKeepTheNewSurfacesOff() throws {
        let old = try JSONDecoder().decode(WallpaperEffectsSettings.self, from: Data("{}".utf8))
        #expect(!old.waterEnabled && !old.sandEnabled)
        let malformed = try JSONDecoder().decode(WallpaperEffectsSettings.self,
            from: Data(#"{"waterLevel":99,"sandDepth":-1,"waterStrength":2}"#.utf8))
        #expect(malformed.waterLevel == 1 && malformed.sandDepth == 0 && malformed.waterStrength == 1)
        for preset in [WallpaperEffectsPreset.sand, .water, .frost] {
            #expect(try JSONDecoder().decode(WallpaperEffectsSettings.self, from: JSONEncoder().encode(preset.settings)) == preset.settings)
        }
    }

    @Test @MainActor func sandBlowsLocallyAndLiveDepthChangesReuseTheBed() throws {
        let sand = WallpaperSandLayer(), size = CGSize(width: 640, height: 400)
        var settings = WallpaperEffectsPreset.sand.settings
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        sand.render(settings: settings, size: size, time: 0, cursor: nil)
        let original = try rendered(sand, size: size)
        let generation = sand.textureGeneration
        sand.render(settings: settings, size: size, time: 1.0/60, cursor: CGPoint(x: 0, y: 0.8))
        #expect(sand.activeGrainCount == 0)
        for i in 2...30 { sand.render(settings: settings, size: size, time: Double(i)/60, cursor: CGPoint(x: 0, y: -0.75)) }
        #expect(sand.activeGrainCount > 0 && sand.activeGrainCount <= 240)
        let blown = try rendered(sand, size: size)
        #expect(original != blown)
        #expect(original[20*640*4+320*4+3] == 0, "Sand must leave the upper wallpaper clear")
        for i in 31...400 { sand.render(settings: settings, size: size, time: Double(i)/60, cursor: nil) }
        #expect(sand.activeGrainCount == 0)
        #expect(try rendered(sand, size: size) == original)
        for i in 1...40 {
            settings.sandDepth = Double(i)/50
            sand.render(settings: settings, size: size, time: 7+Double(i)/60, cursor: nil)
        }
        #expect(sand.textureGeneration == generation)
    }

    @Test(arguments: [0.0, 0.2, 0.65, 1.0]) @MainActor
    func actualWaterPixelsStayBelowTheSelectedLevel(level: Double) throws {
        let renderer = try #require(WallpaperGlassRainRenderer())
        let device = renderer.device, queue = try #require(device.makeCommandQueue())
        let size = CGSize(width: 320, height: 200)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 320, height: 200, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]; descriptor.storageMode = .shared
        let target = try #require(device.makeTexture(descriptor: descriptor))
        var settings = WallpaperEffectsPreset.water.settings
        settings.waterLevel = level
        let input = CIImage(color: CIColor(red: 0.2, green: 0.4, blue: 0.6)).cropped(to: CGRect(origin: .zero, size: size))
        let command = try #require(queue.makeCommandBuffer())
        try renderer.encode(command: command, target: target,
            source: .init(image: input, gravity: .resize, revision: 1, label: "test-water"), settings: settings,
            size: size, contentFrame: CGRect(origin: .zero, size: size), instances: [])
        command.commit(); command.waitUntilCompleted()
        #expect(command.error == nil)
        var pixels = [UInt8](repeating: 0, count: 320*200*4)
        target.getBytes(&pixels, bytesPerRow: 1280, from: MTLRegionMake2D(0, 0, 320, 200), mipmapLevel: 0)
        for row in stride(from: 4, to: 196, by: 4) {
            let y = 1 - Double(row)/200
            let alpha = pixels[(row*320+160)*4+3]
            if y > level + 0.02 { #expect(alpha == 0, "No water above its surface") }
            if y < level - 0.02 { #expect(alpha == 255, "Water fills upward from the bottom") }
        }
    }

    @Test @MainActor func underwaterMouseMotionChangesRefractedPixelsAndDryMotionDoesNot() throws {
        let renderer = try #require(WallpaperGlassRainRenderer())
        let queue = try #require(renderer.device.makeCommandQueue())
        let size = CGSize(width: 320, height: 200)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 320, height: 200, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]; descriptor.storageMode = .shared
        let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
        let input = try #require(CIFilter(name: "CICheckerboardGenerator", parameters: ["inputWidth": 8])?.outputImage)
            .cropped(to: CGRect(origin: .zero, size: size))
        var settings = WallpaperEffectsPreset.water.settings; settings.waterLevel = 0.6
        var wet = WallpaperWaterSimulation(), dry = WallpaperWaterSimulation()
        for i in 0..<45 {
            wet.advance(deltaTime: 1.0/60, cursor: CGPoint(x: -0.5+Double(i)/60, y: -0.5), settings: settings)
            dry.advance(deltaTime: 1.0/60, cursor: CGPoint(x: -0.5+Double(i)/60, y: 0.8), settings: settings)
        }
        func pixels(_ state: WallpaperWaterSimulation) throws -> [UInt8] {
            let command = try #require(queue.makeCommandBuffer())
            try renderer.encode(command: command, target: target,
                source: .init(image: input, gravity: .resize, revision: 1, label: "test-ripples"), settings: settings,
                size: size, contentFrame: CGRect(origin: .zero, size: size), instances: [], waterState: state)
            command.commit(); command.waitUntilCompleted()
            try #require(command.error == nil)
            var result = [UInt8](repeating: 0, count: 320*200*4)
            target.getBytes(&result, bytesPerRow: 1280, from: MTLRegionMake2D(0, 0, 320, 200), mipmapLevel: 0)
            return result
        }
        let a = try pixels(dry), b = try pixels(wet)
        #expect(Array(a.prefix(40)) == Array(b.prefix(40))) // Far corner above both waves and spray.
        #expect(zip(a,b).filter { abs(Int($0)-Int($1)) > 15 }.count > 200,
            "Mouse waves must distort the real image, not just draw rings over it")
    }

    @Test(arguments: [WallpaperEffectsPreset.sand, .water], [false, true]) @MainActor
    func surfacesSuspendForManualIdleAndMissingLockEvents(preset: WallpaperEffectsPreset, automatic: Bool) {
        for saver in [false, true] { checkPolicy(preset: preset, automatic: automatic, saver: saver) }
    }

    @MainActor private func checkPolicy(preset: WallpaperEffectsPreset, automatic: Bool, saver: Bool) {
        let view = WallpaperEffectsView(content: NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 250)), store: nil, isScreenSaver: saver)
        view.update(settings: preset.settings)
        var activity = WallpaperEffectsActivity()
        activity.screenSaverPresentation = saver
        view.applyActivity(activity); #expect(view.isAnimating)
        if automatic { activity.screenSaverActive = true; view.applyActivity(activity); #expect(view.isAnimating == saver) }
        activity.screenSaverActive = false
        for lock in [true, nil] as [Bool?] {
            activity.sessionLocked = lock; view.applyActivity(activity); #expect(view.isAnimating == saver)
        }
        activity.sleeping = true; view.applyActivity(activity); #expect(!view.isAnimating)
        activity.sleeping = false; view.applyActivity(activity); #expect(view.isAnimating == saver)
        activity.sessionLocked = false; view.applyActivity(activity); #expect(view.isAnimating)
        activity.windowVisible = false; view.applyActivity(activity); #expect(!view.isAnimating)
        #expect(view.window == nil)
    }

    private func rendered(_ layer: CALayer, size: CGSize) throws -> [UInt8] {
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
            bytesPerRow: Int(size.width)*4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        layer.render(in: context)
        return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt8.self), count: Int(size.width*size.height)*4))
    }
}
