import AppKit
import CoreImage
import Metal
import Testing
@testable import AuraWallpaperCore

@Suite(.serialized)
struct WallpaperWaterPocketTests {
    @Test(arguments: [30.0, 60.0])
    func pocketFollowsSubmergedCursorAtRestAndClosesAfterLeaving(fps: Double) {
        var settings = WallpaperEffectsPreset.water.settings
        settings.waterLevel = 0.65
        var water = WallpaperWaterSimulation()
        for _ in 0..<Int(fps*0.5) {
            water.advance(deltaTime: 1/fps, cursor: CGPoint(x: -0.3,y: -0.6), settings: settings)
        }
        #expect(water.submergedCursor == CGPoint(x: 0.35,y: 0.2))
        #expect(water.pocketPresence > 0.999)
        let radius = water.pocketRadius(settings: settings,size: CGSize(width: 1000,height: 600))*600
        #expect(radius > 3 && radius < 10, "The default pocket must stay small")
        water.advance(deltaTime: 1/fps,cursor: CGPoint(x: 0.6,y: -0.5),settings: settings)
        #expect(water.pocketCenter == CGPoint(x: 0.8,y: 0.25) && water.stirringEnergy > 0.1)
        settings.waterCursorRadius = 0
        #expect(water.pocketRadius(settings: settings,size: CGSize(width: 1000,height: 600)) == 0)
        settings.waterCursorRadius = 0.2
        for _ in 0..<Int(fps) { water.advance(deltaTime: 1/fps,cursor: CGPoint(x: 0,y: 0.95),settings: settings) }
        #expect(water.submergedCursor == nil && water.pocketPresence < 1e-8)
        settings.reactsToCursor = false
        water.advance(deltaTime: 1/fps,cursor: CGPoint(x: 0,y: -0.8),settings: settings)
        #expect(water.submergedCursor == nil)
    }

    @Test func olderSettingsGetASmallPocketAndRadiusIsSavedAndNormalized() throws {
        let old = try JSONDecoder().decode(WallpaperEffectsSettings.self,from: Data(#"{"enabled":true,"waterEnabled":true}"#.utf8))
        #expect(old.waterCursorRadius == 0.2)
        var settings = old
        settings.waterCursorRadius = 0.67
        #expect(try JSONDecoder().decode(WallpaperEffectsSettings.self,from: JSONEncoder().encode(settings)) == settings)
        settings.waterCursorRadius = .nan
        #expect(settings.normalized().waterCursorRadius == 0.2)
        settings.waterCursorRadius = 5
        #expect(settings.normalized().waterCursorRadius == 1)
    }

    @Test(arguments: [30.0,60.0])
    func motionDeepInsideTheWaterStillStirsItsUpperSurface(fps: Double) {
        var settings = WallpaperEffectsPreset.water.settings; settings.waterLevel = 0.78
        let heldPoint = CGPoint(x: 0,y: -0.75)
        var water = WallpaperWaterSimulation()
        for _ in 0..<Int(fps*10) { water.advance(deltaTime: 1/fps,cursor: heldPoint,settings: settings) }
        var held = water
        for i in 0..<Int(fps*2) {
            let t = Double(i)/fps
            water.advance(deltaTime: 1/fps,cursor: CGPoint(x: sin(t*5)*0.45,y: -0.75),settings: settings)
            held.advance(deltaTime: 1/fps,cursor: heldPoint,settings: settings)
        }
        #expect(water.peakDisplacement > 0.003 && water.peakDisplacement > held.peakDisplacement*3)
        #expect(water.submergedCursor != nil && water.pocketPresence > 0.999)
        #expect(water.splashCount > held.splashCount)
    }

    @Test(arguments: [CGSize(width: 320,height: 200),CGSize(width: 200,height: 320)]) @MainActor
    func gpuClearsOnlyATinyCircularPocketAndRadiusChangesImmediately(size: CGSize) throws {
        let renderer = try #require(WallpaperGlassRainRenderer())
        let queue = try #require(renderer.device.makeCommandQueue())
        let width = Int(size.width),height = Int(size.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,width: width,height: height,mipmapped: false)
        descriptor.usage = [.renderTarget,.shaderRead]; descriptor.storageMode = cpuReadableStorage
        let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
        let input = CIImage(color: CIColor(red: 0.2,green: 0.4,blue: 0.6)).cropped(to: CGRect(origin: .zero,size: size))
        var settings = WallpaperEffectsPreset.water.settings; settings.waterLevel = 0.65
        var water = WallpaperWaterSimulation()
        for _ in 0..<30 { water.advance(deltaTime: 1.0/60,cursor: CGPoint(x: -0.3,y: -0.6),settings: settings,aspect: size.width/size.height) }
        func pixels(radius: Double) throws -> [UInt8] {
            var configured = settings; configured.waterCursorRadius = radius
            let command = try #require(queue.makeCommandBuffer())
            try renderer.encode(command: command,target: target,
                source: .init(image: input,gravity: .resize,revision: 1,label: "test-water-pocket"),settings: configured,
                size: size,contentFrame: CGRect(origin: .zero,size: size),instances: [],waterState: water)
            command.commit(); command.waitUntilCompleted()
            try #require(command.error == nil)
            var bytes = [UInt8](repeating: 0,count: width*height*4)
            target.readBytes(&bytes,bytesPerRow: width*4,from: MTLRegionMake2D(0,0,width,height),mipmapLevel: 0)
            return bytes
        }
        let solid = try pixels(radius: 0), small = try pixels(radius: 0.2), large = try pixels(radius: 1)
        let x = Int(size.width*0.35),y = Int(size.height*0.8)
        func alpha(_ bytes: [UInt8],_ dx: Int,_ dy: Int) -> UInt8 { bytes[((y+dy)*width+x+dx)*4+3] }
        #expect(alpha(solid,0,0) == 255 && alpha(small,0,0) == 0)
        #expect(alpha(small,8,0) == 255 && alpha(small,0,8) == 255)
        let horizontal = (-8...8).filter { alpha(small,$0,0) < 32 }.count
        let vertical = (-8...8).filter { alpha(small,0,$0) < 32 }.count
        #expect(abs(horizontal-vertical) <= 1, "The pocket must stay circular on portrait displays")
        var tinyCount = 0,bigCount = 0
        for dy in -12...12 { for dx in -12...12 {
            if alpha(small,dx,dy) < 32 { tinyCount += 1 }
            if alpha(large,dx,dy) < 32 { bigCount += 1 }
        } }
        #expect(tinyCount > 2 && tinyCount < 60 && bigCount > tinyCount*3)
    }
}
