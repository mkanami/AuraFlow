import AppKit
import CoreImage
import Metal
import Testing
@testable import AuraWallpaperCore

@Suite(.serialized)
struct WallpaperWaterSplashTests {
    @Test(arguments: [30.0, 60.0])
    func plungingKicksTheSurfaceThrowsDropsAndSettlesWithoutAddingWater(fps: Double) {
        let settings = WallpaperEffectsPreset.water.settings
        var water = WallpaperWaterSimulation()
        water.advance(deltaTime: 1/fps, cursor: CGPoint(x: 0, y: 0.6), settings: settings)
        #expect(water.peakDisplacement == 0 && water.droplets.isEmpty)
        water.advance(deltaTime: 1/fps, cursor: CGPoint(x: 0, y: -0.65), settings: settings)
        for _ in 0..<Int(fps*0.12) { water.advance(deltaTime: 1/fps, cursor: nil, settings: settings) }
        #expect(water.peakDisplacement > 0.02, "Entry must visibly displace the waterline")
        #expect(water.splashCount > 0 && !water.droplets.isEmpty)
        #expect(water.droplets.contains { $0.position.y > settings.waterLevel + 0.04 })
        #expect(abs(water.heights.reduce(0,+)) < 1e-8, "Waves must conserve the chosen fill level")
        #expect(water.heights.allSatisfy { $0.isFinite })
        for _ in 0..<Int(fps*20) { water.advance(deltaTime: 1/fps, cursor: nil, settings: settings) }
        #expect(water.droplets.isEmpty && water.peakDisplacement < 0.003)
    }

    @Test(arguments: [30.0, 60.0])
    func underwaterStirringKeepsDrivingWavesWhileDryMotionCreatesNoSplashes(fps: Double) {
        let settings = WallpaperEffectsPreset.water.settings
        var stirred = WallpaperWaterSimulation(), held = WallpaperWaterSimulation(), dry = WallpaperWaterSimulation()
        let start = CGPoint(x: -0.6, y: -0.7)
        stirred.advance(deltaTime: 1/fps, cursor: start, settings: settings)
        held = stirred
        for i in 0..<Int(fps*2) {
            let t = Double(i)/fps
            stirred.advance(deltaTime: 1/fps, cursor: CGPoint(x: sin(t*9)*0.7, y: -0.7 + sin(t*7)*0.12), settings: settings)
            held.advance(deltaTime: 1/fps, cursor: start, settings: settings)
            dry.advance(deltaTime: 1/fps, cursor: CGPoint(x: sin(t*9)*0.7, y: 0.9), settings: settings)
        }
        let active = stirred.heights.reduce(0) { $0 + $1*$1 }
        let resting = held.heights.reduce(0) { $0 + $1*$1 }
        #expect(active > resting*2)
        #expect(stirred.splashCount > held.splashCount + 3)
        #expect(stirred.droplets.count <= 128 && stirred.ripples.count <= 16)
        #expect(stirred.peakDisplacement < 0.27 && stirred.heights.allSatisfy { $0.isFinite })
        #expect(dry.peakDisplacement == 0 && dry.droplets.isEmpty && dry.splashCount == 0)
    }

    @Test @MainActor func gpuDrawsRaisedWaveCrestsAndSprayAboveTheOriginalWaterline() throws {
        let renderer = try #require(WallpaperGlassRainRenderer())
        let queue = try #require(renderer.device.makeCommandQueue())
        let size = CGSize(width: 640, height: 400)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 640, height: 400, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]; descriptor.storageMode = cpuReadableStorage
        let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
        let image = CIImage(color: CIColor(red: 0.16, green: 0.28, blue: 0.42)).cropped(to: CGRect(origin: .zero, size: size))
        var settings = WallpaperEffectsPreset.water.settings; settings.waterLevel = 0.4
        var water = WallpaperWaterSimulation()
        water.advance(deltaTime: 1.0/60, cursor: CGPoint(x: 0, y: 0.5), settings: settings)
        water.advance(deltaTime: 1.0/60, cursor: CGPoint(x: 0, y: -0.5), settings: settings)
        for _ in 0..<6 { water.advance(deltaTime: 1.0/60, cursor: nil, settings: settings) }
        let command = try #require(queue.makeCommandBuffer())
        try renderer.encode(command: command, target: target,
            source: .init(image: image, gravity: .resize, revision: 1, label: "test-splash"), settings: settings,
            size: size, contentFrame: CGRect(origin: .zero, size: size), instances: [], waterState: water)
        command.commit(); command.waitUntilCompleted()
        try #require(command.error == nil)
        var pixels = [UInt8](repeating: 0, count: 640*400*4)
        target.readBytes(&pixels, bytesPerRow: 2560, from: MTLRegionMake2D(0,0,640,400), mipmapLevel: 0)
        var bodyAbove = 0, sprayAbove = 0
        for row in 0..<235 { // The calm waterline is at row 240.
            for col in 150..<490 {
                let alpha = pixels[(row*640+col)*4+3]
                if alpha >= 250 { bodyAbove += 1 }
                else if alpha > 20 { sprayAbove += 1 }
            }
        }
        #expect(bodyAbove > 50, "The actual water body must rise above its resting line")
        #expect(sprayAbove > 20, "Ballistic liquid droplets must be present in GPU pixels")
        #expect(MemoryLayout<WallpaperWaterSimulation.SplashInstance>.stride == 32)
    }
}
