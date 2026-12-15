// Describes this Mac's Metal device and whether it really renders, so GPU test
// results on CI runners can be told apart from AuraFlow bugs.
//
//   xcrun swift .github/scripts/metal_probe.swift
import Foundation
import Metal

func line(_ name: String, _ value: Any) { print("\(name): \(value)") }

guard let device = MTLCreateSystemDefaultDevice() else {
    print("Metal device: none")
    exit(0)
}
let object = device as AnyObject as! NSObject
let architecture = (object.value(forKey: "architecture") as? NSObject)?.value(forKey: "name") as? String
line("Metal device", device.name)
line("Architecture", architecture.map { $0.isEmpty ? "(empty)" : $0 } ?? "(none)")
line("Unified memory", device.hasUnifiedMemory)
line("Low power", device.isLowPower)
line("Removable", device.isRemovable)
line("Family apple7", device.supportsFamily(.apple7))
line("Family mac2", device.supportsFamily(.mac2))

let source = """
#include <metal_stdlib>
using namespace metal;
struct V { float4 p [[position]]; };
vertex V v(uint i [[vertex_id]]) {
    float2 c[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
    V o; o.p = float4(c[i], 0, 1); return o;
}
fragment float4 f() { return float4(0.25, 0.5, 0.75, 1.0); }
"""

/// Clears, then draws a full-screen triangle, and reads one pixel back.
func render(_ mode: MTLStorageMode) -> String {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 8, height: 8, mipmapped: false)
    descriptor.storageMode = mode
    descriptor.usage = [.renderTarget, .shaderRead]
    guard let texture = device.makeTexture(descriptor: descriptor) else { return "makeTexture returned nil" }
    guard let library = try? device.makeLibrary(source: source, options: nil),
          let queue = device.makeCommandQueue(), let command = queue.makeCommandBuffer() else { return "no library or queue" }
    let pipeline = MTLRenderPipelineDescriptor()
    pipeline.vertexFunction = library.makeFunction(name: "v")
    pipeline.fragmentFunction = library.makeFunction(name: "f")
    pipeline.colorAttachments[0].pixelFormat = .bgra8Unorm
    guard let state = try? device.makeRenderPipelineState(descriptor: pipeline) else { return "no pipeline" }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColorMake(1, 0, 0, 1)
    pass.colorAttachments[0].storeAction = .store
    guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return "no encoder" }
    encoder.setRenderPipelineState(state)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.endEncoding()
    if mode == .managed, let blit = command.makeBlitCommandEncoder() {
        blit.synchronize(resource: texture)
        blit.endEncoding()
    }
    command.commit()
    command.waitUntilCompleted()
    if let error = command.error { return "command failed: \(error.localizedDescription)" }
    var pixel = [UInt8](repeating: 0, count: 4)
    texture.getBytes(&pixel, bytesPerRow: 32, from: MTLRegionMake2D(4, 4, 1, 1), mipmapLevel: 0)
    return "BGRA \(pixel) (expect about [191, 128, 64, 255])"
}

line("Render to shared texture", render(.shared))
line("Render to managed texture", render(.managed))

// CoreImage, as AuraFlow's rain lighting samples a frame: a 32x32 render
// of a known color through the default context, a Metal context and the
// software renderer.
import CoreImage
func coreImage(_ name: String, _ context: CIContext) {
    let started = Date()
    let image = CIImage(color: CIColor(red: 0.25, green: 0.5, blue: 0.75)).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
    guard let cg = context.createCGImage(image, from: image.extent, format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)),
          let data = cg.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else {
        line("CoreImage \(name)", "no image after \(String(format: "%.2f", Date().timeIntervalSince(started))) s"); return
    }
    line("CoreImage \(name)", "RGBA \([bytes[0], bytes[1], bytes[2], bytes[3]]) in \(String(format: "%.2f", Date().timeIntervalSince(started))) s (expect about [64, 128, 191, 255])")
}
coreImage("default context", CIContext(options: [.cacheIntermediates: false]))
coreImage("Metal context", CIContext(mtlDevice: device, options: [.cacheIntermediates: false]))
coreImage("software renderer", CIContext(options: [.useSoftwareRenderer: true]))
