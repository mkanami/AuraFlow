import AppKit
import CoreImage
import CoreVideo
import QuartzCore
import Testing
@testable import AuraWallpaperCore
@testable import WallpaperControlApp

@Suite(.serialized)
struct WallpaperLightsTests {
    private let size = CGSize(width: 960, height: 600)

    private func garland(_ edges: [WallpaperLightsEdge] = [.top]) -> WallpaperEffectsSettings {
        var settings = WallpaperEffectsPreset.lights.settings
        settings.lightsEdges = edges
        return settings
    }

    // MARK: - Settings

    @Test func settingsSavedWithTheRemovedSandStillLoadEverythingElse() throws {
        let saved = Data(#"{"enabled":true,"sandEnabled":true,"sandDepth":0.9,"sandCursorRadius":0.1,"waterLevel":0.6,"edgeEffectEnabled":true,"parallaxEnabled":false,"glowEnabled":false}"#.utf8)
        let loaded = try JSONDecoder().decode(WallpaperEffectsSettings.self, from: saved)
        #expect(loaded.enabled && loaded.waterLevel == 0.6 && loaded.edgeEffectEnabled)
        #expect(!loaded.lightsEnabled && !loaded.bubblesEnabled)
        let onlySand = try JSONDecoder().decode(WallpaperEffectsSettings.self,
            from: Data(#"{"enabled":true,"sandEnabled":true,"parallaxEnabled":false,"glowEnabled":false}"#.utf8))
        #expect(!onlySand.hasVisibleEffects, "Nothing may keep a render loop alive for the removed effect")
        let rewritten = try #require(String(data: JSONEncoder().encode(loaded), encoding: .utf8))
        #expect(!rewritten.contains("sand"))
    }

    @Test func garlandChoicesRoundTripAndRepairBadValues() throws {
        var settings = garland([.right, .top, .right])
        settings.lightsPattern = .chase; settings.lightsPalette = .custom
        settings.lightsColor = .init(red: 0.2, green: 0.4, blue: 0.9)
        let normalized = settings.normalized()
        #expect(normalized.lightsEdges == [.top, .right], "Equal choices must save alike, whatever the click order")
        #expect(try JSONDecoder().decode(WallpaperEffectsSettings.self, from: JSONEncoder().encode(normalized)) == normalized)
        let damaged = try JSONDecoder().decode(WallpaperEffectsSettings.self, from: Data("""
            {"lightsEdges":["diagonal"],"lightsPattern":"strobe","lightsPalette":"neon","lightsBrightness":9,
             "lightsColor":{"red":4,"green":-1,"blue":0.5},"bubblesAmount":-3}
            """.utf8))
        #expect(damaged.lightsEdges == [.top] && damaged.lightsPattern == .twinkle && damaged.lightsPalette == .multicolor)
        #expect(damaged.lightsBrightness == 1 && damaged.bubblesAmount == 0)
        #expect(damaged.lightsColor == .init(red: 1, green: 0, blue: 0.5))
    }

    @Test func garlandJoinsEveryEffectWhileTheOthersReplaceEachOther() {
        var settings = WallpaperEffectsSettings()
        settings.lightsColor = .init(red: 0, green: 1, blue: 0); settings.lightsSize = 0.9
        func active() -> [WallpaperEffectsPreset] { WallpaperEffectsPreset.allCases.filter(settings.isActive) }
        settings = settings.toggling(.frost); #expect(active() == [.frost])
        #expect(!settings.parallaxEnabled && !settings.glowEnabled, "One-click effects start clean")
        settings = settings.toggling(.lights); #expect(active() == [.frost, .lights])
        settings = settings.toggling(.frost); #expect(active() == [.lights])
        settings = settings.toggling(.frost); #expect(active() == [.frost, .lights])
        settings = settings.toggling(.water); #expect(active() == [.lights, .water], "The garland stays when the effect behind it changes")
        settings = settings.toggling(.bubbles); #expect(active() == [.lights, .bubbles])
        settings = settings.toggling(.lights); #expect(active() == [.bubbles])
        settings = settings.toggling(.frost); #expect(active() == [.frost], "The garland must not come back uninvited")
        settings = settings.toggling(.frost); #expect(active().isEmpty && settings.enabled && !settings.hasVisibleEffects)
        settings = settings.toggling(.lights); #expect(active() == [.lights])
        settings = settings.toggling(.water); #expect(active() == [.lights, .water])
        settings = settings.toggling(.water); #expect(active() == [.lights], "Turning Water off leaves the lights on")
        #expect(settings.lightsSize == 0.9 && settings.lightsColor == .init(red: 0, green: 1, blue: 0))
    }

    @Test(arguments: [WallpaperEffectsPreset.frost, .water, .bubbles])
    func garlandAndAnEffectCombineInEitherOrderAndAlone(scene: WallpaperEffectsPreset) {
        func active(_ settings: WallpaperEffectsSettings) -> Set<WallpaperEffectsPreset> {
            Set(WallpaperEffectsPreset.allCases.filter(settings.isActive))
        }
        let sceneFirst = WallpaperEffectsSettings().toggling(scene).toggling(.lights)
        let garlandFirst = WallpaperEffectsSettings().toggling(.lights).toggling(scene)
        #expect(active(sceneFirst) == [scene, .lights] && active(garlandFirst) == [scene, .lights])
        #expect(sceneFirst.normalized() == garlandFirst.normalized(), "The click order must not matter")
        #expect(active(sceneFirst.toggling(scene)) == [.lights])
        #expect(active(sceneFirst.toggling(.lights)) == [scene])

        // Extras the user added by hand survive the garland, and leave with the effect they came with.
        var extras = sceneFirst
        extras.glassRainEnabled = true
        #expect(extras.toggling(.lights).toggling(.lights).glassRainEnabled)
        for other in [WallpaperEffectsPreset.frost, .water, .bubbles] where other != scene {
            let next = extras.toggling(other)
            #expect(active(next) == [other, .lights] && !next.glassRainEnabled)
        }

        // Effects switched off as a whole start clean, without a hidden leftover.
        var off = sceneFirst
        off.enabled = false
        #expect(active(off.toggling(.lights)) == [.lights])
        #expect(active(off.toggling(scene)) == [scene])
    }

    @Test(arguments: [false, true], [false, true]) @MainActor
    func choosingAGarlandNeverTouchesLoginLockScreenOrPlayback(login: Bool, lock: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AuraLights-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let configURL = root.appendingPathComponent("config.json")
        let bytes = try JSONEncoder().encode(ControlConfig(video_path: "/unopened/source.mp4", playback_speed: 1, volume: 0,
            autostart: login, show_on_lock_screen: lock, scale_mode: "fill"))
        try bytes.write(to: configURL)
        let controller = MockNativeWallpaperController()
        controller.statusConfigAutostart = login
        controller.statusShowOnLockScreen = lock
        let model = AppViewModel(controller: controller, appSupportDirectoryURL: root)
        model.toggleWallpaperEffect(.frost)
        model.toggleWallpaperEffect(.lights)
        model.setWallpaperEffect(\.lightsEdges, [.left, .right])
        model.setWallpaperEffect(\.lightsPalette, .custom)
        let reopened = AppViewModel(controller: controller, appSupportDirectoryURL: root)
        #expect(reopened.wallpaperEffects == model.wallpaperEffects)
        #expect(reopened.wallpaperEffects.isActive(.frost) && reopened.wallpaperEffects.isActive(.lights))
        #expect(reopened.wallpaperEffects.lightsEdges == [.left, .right])
        #expect(try Data(contentsOf: configURL) == bytes)
        #expect(controller.startCallCount == 0 && controller.stopCallCount == 0 && controller.resumeCallCount == 0)
        #expect(controller.clearCallCount == 0 && controller.lockCallCount == 0 && controller.syncLockScreenCallCount == 0)
    }

    // MARK: - Light patterns

    @Test func everyPatternStaysSafeForPhotosensitiveViewers() {
        for pattern in WallpaperLightsPattern.allCases {
            for speed in [0.0, 0.35, 1] {
                let cycles = WallpaperLightsPattern.cyclesPerSecond(speed: speed)
                #expect(cycles <= 1.5)
                for bulb in 0..<12 {
                    // Count bright flashes over ten seconds; WCAG allows three a second.
                    var flashes = 0, dark = false
                    for frame in 0..<600 {
                        let level = pattern.brightness(bulb: bulb, phase: Double(frame) / 60 * cycles)
                        #expect(level >= 0.08 && level <= 1.0001, "A bulb dims but never disappears")
                        if level < 0.3 { dark = true } else if level > 0.8, dark { dark = false; flashes += 1 }
                    }
                    #expect(flashes <= 16)
                    #expect(pattern == .steady ? flashes == 0 : true)
                }
            }
        }
        let blink = WallpaperLightsPattern.blink
        #expect(blink.brightness(bulb: 0, phase: 0.25) > 0.95 && blink.brightness(bulb: 1, phase: 0.25) < 0.15,
            "Blinking bulbs take turns, so the string never flashes as a whole")
    }

    @Test func palettesKeepTheirColorsAndCustomUsesTheUsersOwn() {
        let mine = WallpaperLightsColor(red: 0.1, green: 0.2, blue: 0.3)
        #expect(WallpaperLightsPalette.custom.colors(custom: mine) == [mine])
        #expect(Set(WallpaperLightsPalette.multicolor.colors(custom: mine)).count == 5)
        for palette in WallpaperLightsPalette.allCases where palette != .custom {
            #expect(!palette.colors(custom: mine).contains(mine) && !palette.colors(custom: mine).isEmpty)
        }
    }

    // MARK: - Placement

    @Test(arguments: WallpaperLightsEdge.allCases)
    func bulbsHangOnlyAlongTheChosenEdgeAndInsideTheScreen(edge: WallpaperLightsEdge) {
        for screen in [CGSize(width: 1512, height: 982), CGSize(width: 3440, height: 1440), CGSize(width: 900, height: 1600), CGSize(width: 320, height: 200)] {
            for bulbSize in [0.0, 0.45, 1] {
                let layout = WallpaperLightsLayout(.init(size: screen, edges: [edge], bulbSize: bulbSize, insets: .init()))
                #expect(layout.bulbs.count >= 6 && layout.bulbs.count <= WallpaperLightsLayout.maximumBulbsPerEdge + WallpaperLightsLayout.bulbsPerSwag)
                let bounds = CGRect(origin: .zero, size: screen)
                for bulb in layout.bulbs {
                    #expect(bulb.edge == edge && bounds.contains(bulb.center))
                    let distance: CGFloat
                    switch edge {
                    case .top: distance = screen.height - bulb.center.y; #expect(bulb.center.y < bulb.anchor.y)
                    case .bottom: distance = bulb.center.y; #expect(bulb.center.y > bulb.anchor.y)
                    case .left: distance = bulb.center.x; #expect(bulb.center.x > bulb.anchor.x)
                    case .right: distance = screen.width - bulb.center.x; #expect(bulb.center.x < bulb.anchor.x)
                    }
                    #expect(distance < layout.bulbLength * 3, "The garland must stay near its edge")
                }
            }
        }
    }

    @Test @MainActor func theMenuBarNotchAndDockNeverCoverTheGarland() {
        let screen = CGRect(x: -1512, y: 100, width: 1512, height: 982)
        let visible = CGRect(x: -1512 + 70, y: 100 + 84, width: 1512 - 70, height: 982 - 84 - 33)
        let insets = WallpaperEffectsView.lightsInsets(frame: screen, visibleFrame: visible, notch: 38)
        #expect(insets == WallpaperLightsInsets(top: 38, left: 70, bottom: 84, right: 0))
        #expect(WallpaperEffectsView.lightsInsets(frame: screen, visibleFrame: screen, notch: 0) == WallpaperLightsInsets())
        let layout = WallpaperLightsLayout(.init(size: screen.size, edges: WallpaperLightsEdge.allCases, bulbSize: 0.45, insets: insets))
        for bulb in layout.bulbs {
            #expect(bulb.center.x >= 70 && bulb.center.y >= 84 && bulb.center.y <= 982 - 38)
        }
    }

    // MARK: - Rendering

    @Test @MainActor func animationAndSlidersReuseBulbsAndTextures() {
        let lights = WallpaperLightsLayer()
        var settings = garland(WallpaperLightsEdge.allCases)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        lights.render(settings: settings, size: size, time: 0, cursor: nil)
        #expect(lights.bulbEdges == Set(WallpaperLightsEdge.allCases))
        let textures = lights.textureGeneration, layouts = lights.layoutGeneration, levels = lights.bulbLevels
        for frame in 1...180 {
            settings.lightsBrightness = 0.4 + Double(frame) / 400
            settings.lightsSpeed = Double(frame) / 180
            lights.render(settings: settings, size: size, time: Double(frame) / 60, cursor: nil)
        }
        #expect(lights.bulbLevels != levels, "Lights must twinkle")
        #expect(lights.textureGeneration == textures && lights.layoutGeneration == layouts)
        for pattern in WallpaperLightsPattern.allCases {
            settings.lightsPattern = pattern
            lights.render(settings: settings, size: size, time: 3.1, cursor: nil)
        }
        #expect(lights.textureGeneration == textures && lights.layoutGeneration == layouts)
        settings.lightsEdges = [.bottom]
        lights.render(settings: settings, size: size, time: 3.2, cursor: nil)
        #expect(lights.bulbEdges == [.bottom] && lights.textureGeneration == textures)
        for step in 0..<60 {
            settings.lightsPalette = .custom
            settings.lightsColor = .init(red: Double(step) / 60, green: 0.5, blue: 0.5)
            lights.render(settings: settings, size: size, time: 3.3 + Double(step) / 60, cursor: nil)
        }
        #expect(lights.textureGeneration <= textures + 60)
        settings.lightsEnabled = false
        lights.render(settings: settings, size: size, time: 5, cursor: nil)
        #expect(lights.isHidden && lights.bulbCount == 0)
    }

    @Test(arguments: [30.0, 60.0, 120.0]) @MainActor
    func lightChangesAtThirtyFramesWhileSettingsApplyAtOnce(fps: Double) {
        let lights = WallpaperLightsLayer()
        var settings = garland(WallpaperLightsEdge.allCases)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for frame in 0..<Int(fps * 2) { lights.render(settings: settings, size: size, time: Double(frame) / fps, cursor: nil) }
        #expect(abs(lights.updateCount - 60) <= 2, "Compositing the garland more often only steals time from scrolling")
        let updates = lights.updateCount
        settings.lightsEdges = [.left]
        lights.render(settings: settings, size: size, time: 2, cursor: nil)
        #expect(lights.updateCount == updates + 1 && lights.bulbEdges == [.left])
    }

    @Test @MainActor func aPassingCursorSwingsNearbyBulbsWhichThenSettle() {
        let lights = WallpaperLightsLayer()
        var settings = garland()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        func sweep(y: Double) {
            lights.stop()
            for frame in 0..<30 {
                lights.render(settings: settings, size: size, time: Double(frame) / 60, cursor: CGPoint(x: -0.8 + Double(frame) / 20, y: y))
            }
        }
        sweep(y: -0.5)
        #expect(lights.maximumSwing == 0, "A cursor far from the string must not move it")
        sweep(y: 0.94)
        #expect(lights.maximumSwing > 0.02 && lights.maximumSwing <= 0.95)
        for frame in 30..<600 { lights.render(settings: settings, size: size, time: Double(frame) / 60, cursor: nil) }
        #expect(lights.maximumSwing == 0)
        settings.reactsToCursor = false
        sweep(y: 0.94)
        #expect(lights.maximumSwing == 0)
    }

    @Test @MainActor func lockScreenMoviesShowTheGarlandTogetherWithFrostWaterAndBubbles() throws {
        let plain = try movieFrame(WallpaperEffectsSettings())
        var settings = garland([.top])
        settings.lightsPattern = .steady; settings.lightsBrightness = 1
        settings.lightsPalette = .custom; settings.lightsColor = .init(red: 1, green: 0, blue: 0)
        let lights = try movieFrame(settings)
        #expect(changed(plain, lights, rows: 0..<30) > 100 && changed(plain, lights, rows: 150..<200) == 0)
        #expect(reds(lights, rows: 0..<40) > 60, "The bulbs must carry the chosen color")

        var frost = WallpaperEffectsPreset.frost.settings
        let ice = try movieFrame(frost)
        #expect(changed(plain, ice, rows: 180..<200) > 100)
        frost.lightsEnabled = true; frost.lightsPattern = .steady; frost.lightsBrightness = 1
        frost.lightsPalette = .custom; frost.lightsColor = settings.lightsColor
        let both = try movieFrame(frost)
        #expect(changed(ice, both, rows: 0..<30) > 100, "The garland must show over the ice")
        #expect(changed(plain, both, rows: 180..<200) > 100, "The ice must stay under the garland")

        var water = WallpaperEffectsPreset.water.settings
        water.waterLevel = 1; water.lightsEnabled = true; water.lightsPattern = .steady; water.lightsBrightness = 1
        water.lightsPalette = .custom; water.lightsColor = settings.lightsColor; water.lightsEdges = [.bottom]
        #expect(reds(try movieFrame(water), rows: 160..<200) > 60, "Water must not wash over the bulbs")
        water.waterLevel = 0.5; water.lightsEdges = [.top]
        let waterOnly = { var only = water; only.lightsEnabled = false; return only }()
        let pool = try movieFrame(waterOnly), litPool = try movieFrame(water)
        #expect(changed(plain, pool, rows: 150..<200) > 100 && changed(plain, litPool, rows: 150..<200) > 100,
            "The water must stay under the garland")
        #expect(reds(litPool, rows: 0..<40) > 60 && reds(pool, rows: 0..<200) == 0)

        var bubbles = WallpaperEffectsPreset.bubbles.settings
        bubbles.bubblesAmount = 1; bubbles.bubblesSize = 1
        // Bubbles arrive one by one over the first moments.
        let soap = try movieFrame(bubbles, after: 20)
        bubbles.lightsEnabled = true; bubbles.lightsPattern = .steady; bubbles.lightsBrightness = 1
        bubbles.lightsPalette = .custom; bubbles.lightsColor = settings.lightsColor; bubbles.lightsEdges = [.top]
        let litSoap = try movieFrame(bubbles, after: 20)
        #expect(changed(plain, soap, rows: 60..<200) > 100 && changed(plain, litSoap, rows: 60..<200) > 100,
            "The bubbles must keep rising behind the garland")
        #expect(reds(litSoap, rows: 0..<40) > 60)
    }

    @Test @MainActor func garlandDrawnIntoAMovieLooksLikeTheLayersOnTheDesktop() throws {
        func bitmap(_ draw: (CGContext) -> Void) throws -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: 640 * 400 * 4)
            try pixels.withUnsafeMutableBytes { bytes in
                let context = try #require(CGContext(data: bytes.baseAddress, width: 640, height: 400, bitsPerComponent: 8,
                    bytesPerRow: 640 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.setFillColor(CGColor(srgbRed: 0.1, green: 0.15, blue: 0.25, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
                draw(context)
            }
            return pixels
        }
        for frost in [false, true] {
            let lights = WallpaperLightsLayer()
            var settings = garland(WallpaperLightsEdge.allCases)
            settings.lightsPattern = .twinkle; settings.lightsSize = 1; settings.edgeEffectEnabled = frost
            lights.render(settings: settings, size: CGSize(width: 640, height: 400), time: 1.3, cursor: nil)
            let empty = try bitmap { _ in }
            let layers = try bitmap(lights.render(in:)), drawn = try bitmap(lights.drawGarland(in:))
            let differences = zip(layers, drawn).map { abs(Int($0) - Int($1)) }
            #expect(zip(empty, layers).filter { abs(Int($0) - Int($1)) > 8 }.count > 4_000)
            #expect(differences.max() ?? 0 <= 16, "Only edge smoothing may differ")
        }
        let hidden = WallpaperLightsLayer()
        hidden.render(settings: WallpaperEffectsSettings(), size: CGSize(width: 640, height: 400), time: 0, cursor: nil)
        #expect(try bitmap(hidden.drawGarland(in:)) == bitmap { _ in })
    }

    /// Manual locks, idle savers, missing notifications, sleep and unlock share one policy.
    @Test(arguments: [WallpaperEffectsPreset.frost, .water, .bubbles],
        [(false, false), (false, true), (true, false), (true, true)]) @MainActor
    func effectsWithGarlandFollowTheSharedLockPolicy(scene: WallpaperEffectsPreset, policy: (automatic: Bool, saver: Bool)) {
        let (automatic, saver) = policy
        let settings = scene.settings.toggling(.lights)
        let view = WallpaperEffectsView(content: NSView(frame: CGRect(origin: .zero, size: size)), store: nil, isScreenSaver: saver)
        view.update(settings: settings)
        func lightsVisible() -> Bool {
            // A paused surface gets no frames, so pausing alone must hide the lights.
            if view.isAnimating { view.renderFrame(deltaTime: 1.0 / 60, cursor: nil) }
            return view.layer?.sublayers?.contains { $0.name == "lights" && !$0.isHidden } == true
        }
        var activity = WallpaperEffectsActivity()
        activity.screenSaverPresentation = saver
        view.applyActivity(activity)
        #expect(view.isAnimating && lightsVisible())
        if automatic {
            activity.screenSaverActive = true; view.applyActivity(activity)
            #expect(lightsVisible() == saver && activity.sessionLocked == false)
            activity.screenSaverActive = false
        }
        for lock in [true, nil] as [Bool?] {
            activity.sessionLocked = lock; view.applyActivity(activity)
            #expect(view.isAnimating == saver && lightsVisible() == saver)
        }
        activity.sleeping = true; view.applyActivity(activity)
        #expect(!view.isAnimating && !lightsVisible())
        activity.sleeping = false; view.applyActivity(activity)
        #expect(lightsVisible() == saver)
        activity.sessionLocked = false; view.applyActivity(activity)
        #expect(view.isAnimating && lightsVisible())
        #expect(view.window == nil)
    }

    @MainActor private func movieFrame(_ settings: WallpaperEffectsSettings, after frames: Int = 3) throws -> [UInt8] {
        let frame = CGSize(width: 320, height: 200)
        let input = CIImage(color: CIColor(red: 0.08, green: 0.12, blue: 0.20)).cropped(to: CGRect(origin: .zero, size: frame))
        var pixel: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]]
        try #require(CVPixelBufferCreate(nil, 320, 200, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &pixel) == kCVReturnSuccess)
        let buffer = try #require(pixel)
        let renderer = try WallpaperEffectsFrameRenderer(size: frame, settings: settings)
        for _ in 0..<frames { try renderer.render(image: input, into: buffer, deltaTime: 1.0 / 30, scaleMode: .fill) }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        return (0..<200).flatMap { row in
            Array(UnsafeBufferPointer(start: base + row * CVPixelBufferGetBytesPerRow(buffer), count: 320 * 4))
        }
    }

    private func changed(_ a: [UInt8], _ b: [UInt8], rows: Range<Int>) -> Int {
        (rows.lowerBound * 1280..<rows.upperBound * 1280).filter { abs(Int(a[$0]) - Int(b[$0])) > 4 }.count
    }

    private func reds(_ pixels: [UInt8], rows: Range<Int>) -> Int {
        (rows.lowerBound * 320..<rows.upperBound * 320).filter { index in
            let blue = Int(pixels[index * 4]), green = Int(pixels[index * 4 + 1]), red = Int(pixels[index * 4 + 2])
            return red > 150 && red > green * 2 && red > blue * 2
        }.count
    }
}
