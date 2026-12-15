import AuraTerminalRendering
import Foundation
import Metal
import SwiftUI
import Testing
@testable import WallpaperControlApp

/// AuraFlow 1.3.6 quit two seconds after launch on Intel macOS 15 in a virtual
/// machine. The Speed and Volume sliders drew their dashes with a SwiftUI
/// Canvas; SwiftUI renders a Canvas through RenderBox's precompiled Metal
/// archive, and Metal aborts the process while loading that archive on a GPU
/// that reports no architecture ("Target device architecture is nil").
///
/// The app's own interface therefore draws with shapes, layers and images, and
/// never with the SwiftUI APIs that need that archive.
@Test func appInterfaceAvoidsSwiftUIRenderingThatNeedsAKnownGPUArchitecture() throws {
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let forbidden = [
        "Canvas {", "Canvas(", ".drawingGroup(", "ShaderLibrary",
        ".layerEffect(", ".colorEffect(", ".distortionEffect(",
    ]
    var findings: [String] = []
    for folder in ["Sources/WallpaperControlApp", "Sources/AuraWallpaperCore"] {
        let root = package.appendingPathComponent(folder)
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines)
            for (index, line) in lines.enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                for pattern in forbidden where code.contains(pattern) {
                    findings.append("\(folder)/\(file.lastPathComponent):\(index + 1): \(pattern)")
                }
            }
        }
    }
    #expect(findings.isEmpty, "These need RenderBox's Metal archive, which aborts on GPUs with no architecture: \(findings)")
}

@Test func sliderDashShapeDrawsTheSameDashesInsideItsFrame() {
    for isEmphasized in [false, true] {
        let size = CGSize(width: 180, height: 6)
        let expected = AuraLegacySliderDashes.path(in: size, isEmphasized: isEmphasized)
        let shape = AuraLegacySliderDashShape(isEmphasized: isEmphasized)
        #expect(shape.path(in: CGRect(origin: .zero, size: size)) == expected)
        let offset = shape.path(in: CGRect(origin: CGPoint(x: 10, y: 4), size: size))
        #expect(offset == expected.offsetBy(dx: 10, dy: 4))
        #expect(expected.boundingRect.width > size.width * 0.9, "Dashes span the track")
    }
}

/// On a GPU without unified memory (Intel Macs with discrete graphics, and
/// GitHub's Intel runner) rendering into a shared texture leaves it empty:
/// the Terminal frame, its Lock Screen copy and the preview's contrast sample
/// came out blank. Textures the CPU or an IOSurface reader sees use
/// auraCPUVisibleTextureStorage and are synchronized after GPU writes.
@Test func texturesNeverAssumeUnifiedMemory() throws {
    let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    var findings: [String] = []
    let root = package.appendingPathComponent("Sources")
    let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
    for case let file as URL in files where ["swift", "m"].contains(file.pathExtension) {
        let text = try String(contentsOf: file, encoding: .utf8)
        for (index, line) in text.components(separatedBy: .newlines).enumerated() {
            let code = line.components(separatedBy: "//").first ?? ""
            if code.range(of: #"storageMode\s*=\s*(\.shared|MTLStorageModeShared)\s*;?\s*$"#, options: .regularExpression) != nil {
                findings.append("\(file.lastPathComponent):\(index + 1)")
            }
        }
    }
    #expect(findings.isEmpty, "Use auraCPUVisibleTextureStorage for textures: \(findings)")
}

@Test func managedTextureReadsBackWhatTheGPURendered() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    #expect(device.auraCPUVisibleTextureStorage == (device.hasUnifiedMemory ? .shared : .managed))
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 4, height: 4, mipmapped: false)
    descriptor.storageMode = .managed
    descriptor.usage = [.renderTarget, .shaderRead]
    let texture = try #require(device.makeTexture(descriptor: descriptor))
    let command = try #require(device.makeCommandQueue()?.makeCommandBuffer())
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0.25, 0.5, 0.75, 1)
    try #require(command.makeRenderCommandEncoder(descriptor: pass)).endEncoding()
    command.auraSynchronizeForCPU(texture)
    command.commit()
    command.waitUntilCompleted()
    var pixel = [UInt8](repeating: 0, count: 4)
    texture.getBytes(&pixel, bytesPerRow: 16, from: MTLRegionMake2D(1, 1, 1, 1), mipmapLevel: 0)
    #expect(abs(Int(pixel[0]) - 191) <= 1 && abs(Int(pixel[1]) - 128) <= 1 && abs(Int(pixel[2]) - 64) <= 1 && pixel[3] == 255)
}
