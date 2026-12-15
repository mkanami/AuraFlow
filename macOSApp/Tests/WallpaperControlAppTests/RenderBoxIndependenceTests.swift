import Foundation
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
