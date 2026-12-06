import AppKit
import QuartzCore
import Testing
@testable import AuraWallpaperCore

@Suite(.serialized)
struct WallpaperEdgeEffectsTests {
    @Test func oldPreferencesKeepEdgesOffAndNewPreferencesRoundTrip() throws {
        let old = try JSONDecoder().decode(WallpaperEffectsSettings.self, from: Data("{}".utf8))
        #expect(!old.edgeEffectEnabled && old.edgeMaterial == .frost)
        let future = try JSONDecoder().decode(WallpaperEffectsSettings.self,
            from: Data(#"{"edgeEffectEnabled":true,"edgeMaterial":"future","edgeCoverage":99,"edgeRecovery":-4}"#.utf8))
        #expect(future.edgeMaterial == .frost && future.edgeCoverage == 1 && future.edgeRecovery == 0)
        var invalid = old
        invalid.edgeIntensity = .nan; invalid.edgeCursorSize = .infinity
        #expect(invalid.normalized().edgeIntensity == old.edgeIntensity)
        #expect(invalid.normalized().edgeCursorSize == old.edgeCursorSize)
        for preset in [WallpaperEffectsPreset.frost, .sunlight, .fireflies] {
            let settings = preset.settings
            #expect(settings.hasAnimatedEffects && !settings.parallaxEnabled && !settings.glowEnabled)
            #expect(try JSONDecoder().decode(WallpaperEffectsSettings.self, from: JSONEncoder().encode(settings)) == settings)
        }
    }

    @Test(arguments: [30.0, 60.0], [CGSize(width: 1920, height: 1080), CGSize(width: 900, height: 1600)])
    func meltingIsLocalFollowsFastSweepsAndRecoversAfterLeaving(fps: Double, size: CGSize) {
        let settings = WallpaperEffectsPreset.frost.settings
        var field = WallpaperEdgeRecovery(size: size)
        let a = CGPoint(x: -1, y: 0.6), b = CGPoint(x: -1, y: -0.6)
        for _ in 0..<Int(fps / 2) { _ = field.advance(cursor: a, deltaTime: 1/fps, settings: settings) }
        #expect(field.opacity(at: a) < 0.02)
        #expect(field.opacity(at: CGPoint(x: 1, y: 0.6)) == 1)
        #expect(field.opacity(at: .zero) == 1)
        _ = field.advance(cursor: b, deltaTime: 1/fps, settings: settings)
        #expect(field.opacity(at: CGPoint(x: -1, y: 0)) < 0.8, "Fast movement must leave a connected melt trail")
        for _ in 0..<Int(fps * 5) { _ = field.advance(cursor: nil, deltaTime: 1/fps, settings: settings) }
        #expect(field.opacity(at: a) == 1 && field.opacity(at: b) == 1)
        let changed = field.advance(cursor: nil, deltaTime: 1/fps, settings: settings)
        #expect(!changed, "A recovered mask must stop uploading pixels")
    }

    @Test func cursorOffNeverInventsAnAmbientMeltAndRecoverySpeedIsIndependent() {
        var settings = WallpaperEffectsPreset.frost.settings
        let size = CGSize(width: 1000, height: 600), point = CGPoint(x: -1, y: 0.7)
        var slow = WallpaperEdgeRecovery(size: size)
        settings.reactsToCursor = false
        for _ in 0..<60 { _ = slow.advance(cursor: point, deltaTime: 1.0/60, settings: settings) }
        #expect(slow.opacity(at: point) == 1)
        settings.reactsToCursor = true
        for _ in 0..<30 { _ = slow.advance(cursor: point, deltaTime: 1.0/60, settings: settings) }
        var fast = slow
        settings.edgeRecovery = 0
        for _ in 0..<60 { _ = slow.advance(cursor: nil, deltaTime: 1.0/60, settings: settings) }
        settings.edgeRecovery = 1
        for _ in 0..<60 { _ = fast.advance(cursor: nil, deltaTime: 1.0/60, settings: settings) }
        #expect(fast.opacity(at: point) > slow.opacity(at: point) + 0.35)
    }

    @Test(arguments: WallpaperEdgeMaterial.allCases, [CGSize(width: 800, height: 500), CGSize(width: 400, height: 700)])
    func materialTexturesLeaveTheCenterClearAndHaveUnevenInnerEdges(material: WallpaperEdgeMaterial, size: CGSize) throws {
        let image = try #require(WallpaperEdgeTexture.make(size: size, scale: 2, material: material, coverage: 0.45))
        let pixels = try rgba(image)
        let width = image.width, height = image.height
        #expect(pixels[(height/2 * width + width/2)*4+3] == 0)
        let margin = Int(Double(min(width, height)) * 0.2)
        for row in stride(from: margin, to: height - margin, by: 9) {
            for col in stride(from: margin, to: width - margin, by: 9) {
                #expect(pixels[(row*width+col)*4+3] == 0, "The rim must never spread across the wallpaper")
            }
        }
        let y = max(1, Int(Double(min(width, height)) * 0.04))
        let alphas = stride(from: margin, to: width - margin, by: 5).map { Int(pixels[(y*width+$0)*4+3]) }
        #expect((alphas.max() ?? 0) - (alphas.min() ?? 0) > 25)
    }

    @Test(arguments: WallpaperEdgeMaterial.allCases, [CGSize(width: 640, height: 400), CGSize(width: 360, height: 640)])
    func coverageSliderRunsFromAFineRimToEveryPixel(material: WallpaperEdgeMaterial, size: CGSize) throws {
        let thin = try #require(WallpaperEdgeTexture.make(size: size, scale: 1, material: material, coverage: 0))
        let full = try #require(WallpaperEdgeTexture.make(size: size, scale: 1, material: material, coverage: 1))
        let narrow = try rgba(thin), covered = try rgba(full)
        let width = full.width, height = full.height
        let margin = Int(Double(min(width, height)) * 0.02)
        for row in stride(from: margin, to: height - margin, by: 13) {
            for col in stride(from: margin, to: width - margin, by: 13) {
                #expect(narrow[(row*width+col)*4+3] == 0, "0% must leave only a fine edge")
                #expect(covered[(row*width+col)*4+3] > 60, "100% must cover every part of the center, including portrait screens")
            }
        }
    }

    @Test(arguments: [30.0, 60.0])
    func fullScreenIceMeltsAtTheCenterAndTheCursorRadiusIsIndependent(fps: Double) {
        var settings = WallpaperEffectsPreset.frost.settings
        settings.edgeCoverage = 1
        settings.edgeCursorSize = 0
        var small = WallpaperEdgeRecovery(size: CGSize(width: 1000, height: 600))
        var large = small
        for _ in 0..<Int(fps) { _ = small.advance(cursor: .zero, deltaTime: 1/fps, settings: settings) }
        settings.edgeCursorSize = 1
        for _ in 0..<Int(fps) { _ = large.advance(cursor: .zero, deltaTime: 1/fps, settings: settings) }
        let near = CGPoint(x: 0.2, y: 0)
        #expect(small.opacity(at: .zero) < 0.02 && small.opacity(at: near) == 1)
        #expect(large.opacity(at: .zero) < 0.02 && large.opacity(at: near) < 0.02)
        #expect(large.opacity(at: CGPoint(x: 1, y: 1)) == 1)
        for _ in 0..<Int(fps * 5) { _ = large.advance(cursor: nil, deltaTime: 1/fps, settings: settings) }
        #expect(large.opacity(at: .zero) == 1 && large.opacity(at: near) == 1)
    }

    @Test @MainActor func fullScreenPixelsMeltAtTheCenterAndRadiusChangesReuseTheTexture() throws {
        let size = CGSize(width: 640, height: 400)
        var settings = WallpaperEffectsPreset.frost.settings
        settings.edgeCoverage = 1
        let layer = WallpaperEdgeLayer()
        layer.rendersSynchronously = true
        layer.render(settings: settings, size: size, scale: 1, time: 0, cursor: nil)
        let frozen = try composed(layer, size: size), generation = layer.textureGeneration
        settings.edgeCursorSize = 0.8
        for frame in 1...30 {
            layer.render(settings: settings, size: size, scale: 1, time: Double(frame)/60, cursor: .zero)
        }
        let melted = try composed(layer, size: size)
        let before = try rgba(frozen), after = try rgba(melted)
        let center = (200 * 640 + 320) * 4
        #expect(Int(before[center]) - Int(after[center]) > 80)
        #expect(before[0] == after[0], "A center melt must preserve distant ice")
        #expect(layer.textureGeneration == generation)
        if let directory = ProcessInfo.processInfo.environment["AURAFLOW_EDGE_PREVIEWS"] {
            let root = URL(fileURLWithPath: directory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try write(frozen, to: root.appendingPathComponent("frost-full-screen.png"))
            try write(melted, to: root.appendingPathComponent("frost-full-screen-melt.png"))
            settings.edgeCoverage = 0
            layer.resetInteraction()
            layer.render(settings: settings, size: size, scale: 1, time: 1, cursor: nil)
            try write(composed(layer, size: size), to: root.appendingPathComponent("frost-thin-rim.png"))
        }
    }

    @Test @MainActor func cachedTextureAndMaskRenderTheActualUpperLeftMeltWithoutMirroring() throws {
        let size = CGSize(width: 960, height: 600)
        var settings = WallpaperEffectsPreset.frost.settings
        let layer = WallpaperEdgeLayer()
        layer.rendersSynchronously = true
        layer.render(settings: settings, size: size, scale: 2, time: 0, cursor: nil)
        let texture = layer.textureGeneration, mask = layer.maskGeneration
        let frozen = try composed(layer, size: size)
        for frame in 1...60 {
            layer.render(settings: settings, size: size, scale: 2, time: Double(frame)/60, cursor: nil)
        }
        #expect(layer.textureGeneration == texture && layer.maskGeneration == mask)
        for frame in 61...90 {
            layer.render(settings: settings, size: size, scale: 2, time: Double(frame)/60, cursor: CGPoint(x: -1, y: 0.65))
        }
        let melted = try composed(layer, size: size)
        let before = try rgba(frozen), after = try rgba(melted)
        // Bitmap rows are top-down. A cursor at positive AppKit Y must clear the upper edge.
        let top = (105 * 960 + 5) * 4, bottom = (495 * 960 + 5) * 4
        #expect(Int(before[top]) - Int(after[top]) > 50)
        #expect(before[bottom] == after[bottom])
        #expect(layer.textureGeneration == texture && layer.maskGeneration > mask)
        for frame in 91...390 {
            layer.render(settings: settings, size: size, scale: 2, time: Double(frame)/60, cursor: nil)
        }
        let recovered = try composed(layer, size: size)
        #expect(try rgba(recovered) == before)
        settings.edgeIntensity = 0.4
        layer.render(settings: settings, size: size, scale: 2, time: 7, cursor: nil)
        #expect(layer.textureGeneration == texture, "Opacity and recovery controls must reuse the material texture")
        if let directory = ProcessInfo.processInfo.environment["AURAFLOW_EDGE_PREVIEWS"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            for (name, image) in [("frost", frozen), ("frost-melt", melted), ("frost-recovered", recovered)] {
                try write(image, to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
            }
            for material in [WallpaperEdgeMaterial.embers, .moss] {
                settings.edgeIntensity = 0.85; settings.edgeMaterial = material
                layer.render(settings: settings, size: size, scale: 2, time: 8, cursor: nil)
                try write(composed(layer, size: size), to: URL(fileURLWithPath: directory).appendingPathComponent(material.rawValue + ".png"))
            }
        }
    }

    @Test(arguments: [false, true], [false, true]) @MainActor
    func edgesSharePauseResumePolicyForManualAndIdleLocks(saver: Bool, automatic: Bool) {
        let view = WallpaperEffectsView(content: NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 250)), store: nil, isScreenSaver: saver)
        view.update(settings: WallpaperEffectsPreset.frost.settings)
        var activity = WallpaperEffectsActivity()
        activity.screenSaverPresentation = saver
        view.applyActivity(activity)
        view.renderFrame(deltaTime: 1.0/30, cursor: CGPoint(x: -1, y: 0))
        #expect(view.isAnimating)
        if automatic {
            activity.screenSaverActive = true // Idle saver before the secure lock.
            view.applyActivity(activity)
            #expect(view.isAnimating == saver)
        }
        for lock in [true, nil] as [Bool?] { // Delayed or missing notifications use sampled state.
            activity.sessionLocked = lock
            view.applyActivity(activity)
            #expect(view.isAnimating == saver)
        }
        activity.sleeping = true; view.applyActivity(activity)
        #expect(!view.isAnimating)
        activity.sleeping = false; activity.sessionLocked = true; view.applyActivity(activity)
        #expect(view.isAnimating == saver)
        activity.sessionLocked = false; activity.screenSaverActive = false
        view.applyActivity(activity)
        #expect(view.isAnimating)
        activity.playbackPaused = true; view.applyActivity(activity)
        #expect(!view.isAnimating)
        activity.playbackPaused = false; view.applyActivity(activity)
        #expect(view.isAnimating)
        activity.windowVisible = false; view.applyActivity(activity) // Unlock hides the saver.
        #expect(!view.isAnimating && view.window == nil && view.hitTest(.zero) == nil)
    }

    private func rgba(_ image: CGImage) throws -> [UInt8] {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pointer = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: pointer, count: image.width * image.height * 4))
    }

    private func composed(_ layer: CALayer, size: CGSize) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let gradient = try #require(CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [NSColor(red: 0.02, green: 0.07, blue: 0.13, alpha: 1).cgColor,
                     NSColor(red: 0.12, green: 0.3, blue: 0.4, alpha: 1).cgColor] as CFArray, locations: [0, 1]))
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        CATransaction.flush()
        layer.render(in: context)
        return try #require(context.makeImage())
    }

    private func write(_ image: CGImage, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: image)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
    }
}
