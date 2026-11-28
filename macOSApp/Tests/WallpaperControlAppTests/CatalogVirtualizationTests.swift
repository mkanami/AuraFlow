import AppKit
@testable import AuraWallpaperEngineCore
import SwiftUI
import Testing
@testable import WallpaperControlApp

/// All windows stay hidden and all wallpaper commands use a mock controller.
@Suite(.serialized) @MainActor
struct CatalogVirtualizationTests {
    @Test func catalogFooterAndPagingPreserveViewport() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        try await Task.sleep(for: .milliseconds(100))
        let items = (0..<240).map { index in
            CatalogWallpaper(id: "paged-\(index)", title: "Landscape \(index)", category: "Scenic",
                attribution: "Test", previewImageURL: nil, sourcePageURL: nil, sources: [])
        }
        model.catalogViewModel.setWallpapersDirectly(items)
        model.catalogViewModel.hasMoreWallpapers = false
        model.catalogViewModel.automaticPaginationPaused = true
        let host = HiddenCatalogHost(WallpaperCatalogGridView(viewModel: model,
            catalogViewModel: model.catalogViewModel), size: NSSize(width: 500, height: 320))
        defer { host.close() }
        try await host.settle()
        let scroll = try #require(host.scrollView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 4_000))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await host.settle()
        let offset = scroll.contentView.bounds.origin.y
        let height = try #require(scroll.documentView?.frame.height)
        let viewportHeight = scroll.contentView.bounds.height
        // SwiftUI can refine its total height estimate for unmeasured rows.
        // Loading state must preserve the actual viewport and its offset.
        for hasMore in [false, true, false] {
            model.catalogViewModel.hasMoreWallpapers = hasMore
            try await host.settle()
            #expect(abs(scroll.contentView.bounds.height - viewportHeight) < 1)
            for loading in [true, false] {
                model.catalogViewModel.isLoadingMore = loading
                try await host.settle()
                #expect(abs(scroll.contentView.bounds.height - viewportHeight) < 1)
                #expect(abs(scroll.contentView.bounds.origin.y - offset) < 1)
            }
        }
        model.catalogViewModel.wallpapers.append(CatalogWallpaper(id: "appended", title: "New landscape",
            category: "Scenic", attribution: "Test", previewImageURL: nil, sourcePageURL: nil, sources: []))
        try await host.settle()
        #expect(abs(scroll.contentView.bounds.origin.y - offset) < 1)
        #expect((scroll.documentView?.frame.height ?? 0) > height)
        model.catalogViewModel.requestScroll(to: "paged-0")
        try await host.settle(milliseconds: 350)
        #expect(scroll.contentView.bounds.origin.y < 3)
        #expect(!host.window.isVisible)
    }

    @Test func catalogRealizesABoundedWorkingSetAcrossLongJumpsAndResize() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let items = (0..<2_000).map { index in
            CatalogWallpaper(id: "virtual-\(index)", title: "Landscape \(index)", category: "Scenic",
                attribution: "Test", previewImageURL: nil, sourcePageURL: nil, sources: [])
        }
        let viewport = CatalogGridViewport()
        let prefetcher = CatalogPosterPrefetcher()
        defer { prefetcher.cancel() }
        let host = HiddenCatalogHost(ScrollView {
            CatalogWallpaperCards(wallpapers: items, localURLs: [:], viewModel: model,
                posterPrefetcher: prefetcher, viewport: viewport, requestMore: {}).equatable()
        }, size: NSSize(width: 500, height: 320))
        defer { host.close() }
        try await host.settle()
        let scroll = try #require(host.scrollView)
        #expect(!viewport.visibleIDs.isEmpty)
        #expect(viewport.visibleIDs.count < 80)
        #expect(viewport.visibleIDs.contains("virtual-0"))
        for size in [NSSize(width: 500, height: 320), NSSize(width: 980, height: 480)] {
            host.window.setContentSize(size)
            try await host.settle()
            host.scrollToBottom(scroll)
            try await host.settle()
            #expect(viewport.visibleIDs.count < 100)
            #expect(viewport.visibleIDs.contains("virtual-1999"))
            #expect(!viewport.visibleIDs.contains("virtual-0"))
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            try await host.settle()
            #expect(viewport.visibleIDs.contains("virtual-0"))
            #expect(!viewport.visibleIDs.contains("virtual-1999"))
        }
        #expect(!host.window.isVisible)
    }

    @Test func downloadedLibraryInspectsOnlyRealizedRowsAndPreservesOffsetDuringStatusUpdates() async throws {
        let root = makeRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appendingPathComponent("poster.png")
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32))
        bitmap.bitmapData?.initialize(repeating: 255, count: 16)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: image)
        let model = makeModel(root: root)
        let items = (0..<2_000).map { index in
            DownloadedCatalogWallpaper(id: "saved-\(index)", wallpaperID: "saved-\(index)",
                title: "Landscape \(index)", category: "Scenic", attribution: "Test", previewImageURL: nil,
                localPreviewPath: image.path, sourcePageURL: nil, localPath: image.path, downloadedAt: .distantPast)
        }
        // Exercise the same observed parent as the actual downloaded popup.
        try await Task.sleep(for: .milliseconds(100))
        model.catalogViewModel.downloadedWallpapers = items
        let host = HiddenCatalogHost(DownloadedWallpapersCard(viewModel: model),
            size: NSSize(width: 760, height: 480))
        defer { host.close() }
        try await host.settle(milliseconds: 500)
        let scroll = try #require(host.scrollView)
        #expect(model.catalogAudioMetadata.audio["saved-0"] == false)
        #expect(model.catalogAudioMetadata.audio.count < 80)
        host.scrollToBottom(scroll)
        try await host.settle(milliseconds: 500)
        #expect(model.catalogAudioMetadata.audio["saved-1999"] == false)
        #expect(model.catalogAudioMetadata.audio.count < 100)
        let offset = scroll.contentView.bounds.origin.y
        let height = scroll.contentView.bounds.height
        for tick in 0..<20 { model.statusMessage = "Fixture status \(tick)" }
        try await host.settle()
        #expect(abs(scroll.contentView.bounds.origin.y - offset) < 1)
        #expect(abs(scroll.contentView.bounds.height - height) < 1)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try await host.settle()
        #expect(scroll.contentView.bounds.origin.y < 1)
        #expect(!host.window.isVisible)
    }

    @Test func wallpaperEngineLibraryKeepsItsViewportAcrossImportStateAndLongJumps() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let projects = (0..<2_000).map { index in
            WallpaperEngineCandidate(url: root.appendingPathComponent("project-\(index)"),
                title: "Local project \(index)", type: "web", error: nil, entryPath: "index.html")
        }
        let content = WallpaperEngineLibraryList(localProjects: projects, managedProjects: [],
            isImporting: false, model: model.wallpaperEngine).equatable()
        let host = HiddenCatalogHost(content, size: NSSize(width: 760, height: 360))
        defer { host.close() }
        try await host.settle()
        let scroll = try #require(host.scrollView)
        host.scrollToBottom(scroll)
        try await host.settle()
        let offset = scroll.contentView.bounds.origin.y
        #expect(offset > 10_000)
        host.hosting.rootView = WallpaperEngineLibraryList(localProjects: projects, managedProjects: [],
            isImporting: true, model: model.wallpaperEngine).equatable()
        try await host.settle()
        #expect(abs(scroll.contentView.bounds.origin.y - offset) < 1)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try await host.settle()
        #expect(scroll.contentView.bounds.origin.y < 1)
        #expect(scroll.contentView.bounds.height <= 361)
        #expect(!host.window.isVisible)
    }

    @Test func wallpaperEngineFolderImportPreservesSelectionsAndViewportAcrossLongJumps() async throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root).wallpaperEngine
        model.candidates = (0..<2_000).map { index in
            WallpaperEngineCandidate(url: root.appendingPathComponent("import-\(index)"),
                title: "Import project \(index)", type: "web", error: nil)
        }
        let lastID = try #require(model.candidates.last?.id)
        model.selectedCandidates = [lastID]
        let host = HiddenCatalogHost(WallpaperEngineProjectPicker(model: model),
            size: NSSize(width: 580, height: 420))
        defer { host.close() }
        try await host.settle()
        let scroll = try #require(host.scrollView)
        #expect(scroll.contentView.bounds.height > 0 && scroll.contentView.bounds.height <= 331)
        host.scrollToBottom(scroll)
        try await host.settle()
        #expect(scroll.contentView.bounds.origin.y > 10_000)
        #expect(model.selectedCandidates == [lastID])
        let offset = scroll.contentView.bounds.origin.y
        let firstID = try #require(model.candidates.first?.id)
        model.selectedCandidates.insert(firstID)
        try await host.settle()
        #expect(abs(scroll.contentView.bounds.origin.y - offset) < 1)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try await host.settle()
        #expect(scroll.contentView.bounds.origin.y < 1)
        #expect(model.selectedCandidates == [firstID, lastID])
        #expect(!host.window.isVisible)
    }

    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("AuraFlow-virtualization-\(UUID())")
    }

    private func makeModel(root: URL) -> AppViewModel {
        AppViewModel(controller: MockNativeWallpaperController(), catalogProvider: VirtualizationOfflineProvider(),
            appSupportDirectoryURL: root)
    }
}

private struct VirtualizationOfflineProvider: WallpaperCatalogProviding {
    func loadCachedCatalog() async -> [CatalogWallpaper]? { [] }
    func fetchCatalog() async throws -> [CatalogWallpaper] { [] }
    func resolveDownloadURL(for wallpaper: CatalogWallpaper) async throws -> URL {
        Issue.record("Scrolling must never resolve wallpaper media")
        throw URLError(.notConnectedToInternet)
    }
}

@MainActor private struct HiddenCatalogHost<Content: View> {
    let hosting: NSHostingView<Content>
    let window: HiddenCatalogWindow

    init(_ content: Content, size: NSSize) {
        _ = NSApplication.shared
        hosting = NSHostingView(rootView: content)
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        window = HiddenCatalogWindow(contentRect: hosting.frame, styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
    }

    var scrollView: NSScrollView? {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(find).first
        }
        return find(hosting)
    }

    func settle(milliseconds: Int = 100) async throws {
        // Hidden windows do not receive normal display passes. Drain several
        // layout/update cycles before reading a lazy container's estimates.
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(max(1, milliseconds / 3)))
        }
        hosting.layoutSubtreeIfNeeded()
    }

    func scrollToBottom(_ scroll: NSScrollView) {
        let bottom = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func close() { window.contentView = nil; window.close() }
}

@MainActor private final class HiddenCatalogWindow: NSWindow {
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place != .out { Issue.record("Never order virtualization test windows on the active Desktop") }
    }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        Issue.record("Never activate virtualization test windows")
    }
}
