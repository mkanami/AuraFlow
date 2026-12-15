import AppKit
import SwiftUI
import Metal
import Testing
@testable import AuraWallpaperCore
@testable import WallpaperControlApp

/// The preview keeps moving behind every scrolling panel, so whatever the
/// panel makes the display blur is blurred again on each frame. Scrolling
/// stuttered everywhere while settings held 619 blurred shadows.
/// All windows stay hidden and all wallpaper commands use a mock controller.
@Suite(.serialized) @MainActor
struct ScrollRenderingCostTests {
    @Test func settingsScrollWithoutReblurringThePanelOrItsSliders() async throws {
        let model = makeModel()
        model.toggleWallpaperEffect(.frost); model.toggleWallpaperEffect(.lights)
        let layers = try await layers(of: SettingsPopupCard(viewModel: model, maximumHeight: 520, initialTab: .effects).frame(width: 620),
            size: CGSize(width: 660, height: 560))
        #expect(layers.count > 100, "The panel must really be laid out for its cost to mean anything")
        #expect(layers.filter(isBlurred).count <= 45)
        #expect(layers.count < 700)
        #expect(!layers.contains { isBlurred($0) && $0.bounds.width > 400 })
    }

    @Test func catalogScrollsWithoutReblurringThePanel() async throws {
        let model = makeModel()
        model.catalogViewModel.setWallpapersDirectly((0..<60).map {
            CatalogWallpaper(id: "cost-\($0)", title: "Landscape \($0)", category: "Scenic", attribution: "Test",
                previewImageURL: nil, sourcePageURL: nil, sources: [])
        })
        model.catalogViewModel.automaticPaginationPaused = true
        let layers = try await layers(of: WallpaperCatalogView(viewModel: model, isCompactLayout: false)
            .frame(width: 1_100, height: 320), size: CGSize(width: 1_140, height: 360))
        #expect(layers.count > 100)
        #expect(!layers.contains { isBlurred($0) && $0.bounds.width > 400 })
    }

    @Test(arguments: [false, true]) func sliderIsAFewLayersAndNoBlur(isEmphasized: Bool) async throws {
        let layers = try await layers(of: AuraLegacySpeedSlider(value: 0.5, range: 0...1, step: 0.01,
            onValueChanged: { _ in }, onEditingChanged: { _ in }, isEmphasized: isEmphasized).frame(width: 560, height: 34),
            size: CGSize(width: 560, height: 34))
        #expect(layers.count < 30, "A view per dash costs the display a layer per dash")
        #expect(!layers.contains(where: isBlurred))
    }

    // ImageRenderer draws through RenderBox's Metal archive, which macOS
    // refuses with an abort on a GPU that reports no architecture (Intel
    // macOS in a virtual machine). The app itself never renders that way.
    @Test(.enabled(if: renderBoxCanDrawOffscreen, "This GPU reports no architecture; RenderBox would abort"),
          arguments: [CGSize(width: 200, height: 260), CGSize(width: 340, height: 170)])
    func drawnShadowLooksLikeTheSystemOne(size: CGSize) throws {
        for (corner, opacity, radius, y) in [(CGFloat(18), 0.30, CGFloat(14), CGFloat(8)), (14, 0.26, 12, 7), (14, 0.18, 4, 2)] {
            let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
            func pixels<V: View>(_ view: V) throws -> [UInt8] {
                try rgba(view.frame(width: size.width, height: size.height).padding(60).background(Color.white))
            }
            let system = try pixels(shape.fill(Color.gray).shadow(color: .black.opacity(opacity), radius: radius, x: 0, y: y))
            let drawn = try pixels(shape.fill(Color.gray)
                .background(AuraPanelShadow(cornerRadius: corner, opacity: opacity, radius: radius, y: y)))
            try #require(system.count == drawn.count)
            let differences = zip(system, drawn).map { abs(Int($0) - Int($1)) }
            #expect(differences.max()! <= 16)
            #expect(Double(differences.reduce(0, +)) / Double(differences.count) < 0.5)
        }
    }

    @Test(.enabled(if: renderBoxCanDrawOffscreen, "This GPU reports no architecture; RenderBox would abort"))
    func drawnShadowNeverDarkensTheGlass() throws {
        let pixels = try rgba(Color.clear.frame(width: 240, height: 160)
            .background(AuraPanelShadow(cornerRadius: 18, opacity: 0.30, radius: 14, y: 8)).padding(60))
        let width = 360 * 2
        func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * 2 * width + x * 2) * 4 + 3] }
        #expect(alpha(180, 140) == 0 && alpha(66, 140) == 0 && alpha(180, 214) == 0, "The text stays on clear glass")
        #expect(alpha(180, 228) > 30, "The shadow falls below the panel")
        #expect(alpha(180, 2) == 0 && alpha(2, 140) == 0)
    }

    private func isBlurred(_ layer: CALayer) -> Bool { layer.shadowOpacity > 0 && layer.shadowPath == nil }

    private func makeModel() -> AppViewModel {
        AppViewModel(controller: MockNativeWallpaperController(), catalogProvider: MockCatalogProvider(wallpapers: []),
            appSupportDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("AuraScrollCost-\(UUID())"))
    }

    private func layers<V: View>(of view: V, size: CGSize) async throws -> [CALayer] {
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }
        for _ in 0..<6 {
            hosting.layoutSubtreeIfNeeded(); hosting.displayIfNeeded(); CATransaction.flush()
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        #expect(!window.isVisible)
        func flatten(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(flatten) }
        return flatten(try #require(hosting.layer))
    }

    /// Only for tests marked `.enabled(if: renderBoxCanDrawOffscreen)`.
    private func rgba<V: View>(_ view: V) throws -> [UInt8] {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels
    }
}

/// Whether SwiftUI's offscreen renderer can run on this Mac's GPU. Read
/// through key-value coding so a missing architecture cannot trap here.
let renderBoxCanDrawOffscreen: Bool = {
    guard let device = MTLCreateSystemDefaultDevice() as? NSObject else { return false }
    let architecture = device.value(forKey: "architecture") as? NSObject
    let name = architecture?.value(forKey: "name") as? String ?? ""
    #if arch(x86_64)
    // GitHub's Intel virtual Macs expose a paravirtual GPU without one.
    if (device.value(forKey: "name") as? String ?? "").localizedCaseInsensitiveContains("paravirtual") { return false }
    #endif
    return !name.isEmpty
}()
