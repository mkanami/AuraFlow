import AppKit
import Combine
import Foundation
import Testing
@testable import WallpaperControlApp

@Test @MainActor func catalogScrollingIndexTracksPagingFiltersSearchAndAudioChanges() {
    let model = CatalogViewModel()
    let items = (0..<40).map { scrollStateCard($0) }
    model.replaceCatalogForDisplay(with: items, hasMoreRemotePages: false)
    #expect(model.filteredWallpapers.count == 12)
    #expect(model.musicCount == 20)
    #expect(model.count(in: .anime) == 6)
    #expect(model.loadNextDeferredPage())
    #expect(model.filteredWallpapers.count == 24)
    #expect(model.count(in: .anime) == 12)
    model.toggleMusic()
    #expect(model.filteredWallpapers.count == 20)
    model.audioStatus["scroll-state-0"] = false
    #expect(model.musicCount == 19)
    #expect(!model.filteredWallpapers.contains { $0.id == "scroll-state-0" })
    model.audioStatus.removeValue(forKey: "scroll-state-0")
    #expect(model.musicCount == 20)
    #expect(model.filteredWallpapers.count == 20)
    model.toggleGroup(.scenic)
    #expect(model.filteredWallpapers.allSatisfy { $0.catalogGroup == .scenic })
    model.searchText = "new scene"
    #expect(model.filteredWallpaperIDs.isEmpty)
    #expect(model.filteredWallpapers.isEmpty)
    model.appendSearchResults([scrollStateCard(1001, title: "New scene")])
    #expect(model.filteredWallpaperIDs == ["scroll-state-1001"])
    #expect(model.filteredWallpapers.map(\.id) == ["scroll-state-1001"])
    model.searchResults.removeAll()
    #expect(model.filteredWallpapers.isEmpty)
    model.searchText = ""
    model.selectedGroup = nil
    model.setWallpapersDirectly([scrollStateCard(99)])
    #expect(model.filteredWallpaperIDs == ["scroll-state-99"])
    #expect(model.musicCount == 0)
    #expect(model.filteredWallpapers.map(\.id) == ["scroll-state-99"])
    #expect(model.count(in: .scenic) == 1)
    model.wallpapers.append(scrollStateCard(100))
    #expect(model.filteredWallpaperIDs == ["scroll-state-99", "scroll-state-100"])
    #expect(model.musicCount == 1)
    #expect(model.filteredWallpapers.count == 2)
}

@Test @MainActor func catalogScrollingRepeatedAudioInspectionDoesNotRepublishKnownMusic() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let metadata = CatalogAudioMetadata(provider: ScrollAudioOfflineProvider(),
        coordinator: CatalogTransferCoordinator(), cacheURL: root.appendingPathComponent("audio.json"))
    var publications = 0
    let subscription = metadata.$audio.dropFirst().sink { _ in publications += 1 }
    defer { subscription.cancel() }
    let item = scrollStateCard(0)
    for _ in 0..<30 { await metadata.inspect(item) }
    #expect(metadata.audio[item.id] == true)
    #expect(publications == 1)
}

@Test func catalogScrollingDecisionCacheDoesNotApproveChangedArtworkMetadata() {
    let clean = scrollStateCard(123)
    for _ in 0..<20 { #expect(CatalogContentPolicy.allows(clean)) }
    let branded = CatalogWallpaper(id: clean.id, title: "HDsoundi", category: clean.category,
        attribution: clean.attribution, previewImageURL: clean.previewImageURL,
        sourcePageURL: clean.sourcePageURL, sources: [])
    #expect(!CatalogContentPolicy.allows(branded))
    let replacedPoster = CatalogWallpaper(id: clean.id, title: clean.title, category: clean.category,
        attribution: clean.attribution, previewImageURL: URL(string: "https://www.desktophut.com/images/1720775444.webp"),
        sourcePageURL: clean.sourcePageURL, sources: [])
    #expect(!CatalogContentPolicy.allows(replacedPoster))
    #expect(CatalogContentPolicy.allows(clean))
}

private func scrollStateCard(_ index: Int, title: String? = nil) -> CatalogWallpaper {
    var item = CatalogWallpaper(id: "scroll-state-\(index)", title: title ?? "Wallpaper \(index)",
        category: index % 2 == 0 ? "Anime" : "Scenic", attribution: "Test",
        previewImageURL: nil, sourcePageURL: nil, sources: [])
    item.hasMusic = index % 2 == 0 ? true : nil
    return item
}

private struct ScrollAudioOfflineProvider: WallpaperCatalogProviding {
    func loadCachedCatalog() async -> [CatalogWallpaper]? { nil }
    func fetchCatalog() async throws -> [CatalogWallpaper] { [] }
    func resolveDownloadURL(for wallpaper: CatalogWallpaper) async throws -> URL { throw URLError(.notConnectedToInternet) }
}

@Test @MainActor func downloadedScrollingIndexTracksMutationReplacementAndDuplicateDownloads() {
    let model = CatalogViewModel()
    func item(_ id: String, wallpaperID: String = "shared", title: String = "Landscape") -> DownloadedCatalogWallpaper {
        DownloadedCatalogWallpaper(id: id, wallpaperID: wallpaperID, title: title,
            category: "Scenic", attribution: "Test", previewImageURL: nil, localPreviewPath: nil,
            sourcePageURL: nil, localPath: "/test/\(id).mp4", downloadedAt: .distantPast)
    }
    let first = item("first"), second = item("second")
    model.downloadedWallpapers = [first, second, item("excluded", title: "Watermarked scene")]
    for _ in 0..<20 {
        #expect(model.visibleDownloadedWallpapers == [first, second])
        #expect(model.downloadedLocalURLs["shared"] == first.localURL)
    }
    model.downloadedWallpapers.removeFirst()
    #expect(model.visibleDownloadedWallpapers == [second])
    #expect(model.downloadedLocalURLs["shared"] == second.localURL)
    let replacement = item("replacement", wallpaperID: "new")
    model.downloadedWallpapers = [replacement]
    #expect(model.visibleDownloadedWallpapers == [replacement])
    #expect(model.downloadedLocalURLs == ["new": replacement.localURL])
    model.downloadedWallpapers.removeAll()
    #expect(model.visibleDownloadedWallpapers.isEmpty)
    #expect(model.downloadedLocalURLs.isEmpty)
}

@Test func indexedCatalogViewportHandlesDuplicatesStaleCardsAndCatalogBoundaries() throws {
    let index = CatalogPreviewViewportIndex(wallpaperIDs: ["a", "a", "b", "c", "d"])
    #expect(index.wallpaperIDs == ["a", "b", "c", "d"])
    let first = try #require(CatalogPreviewViewportPlan.make(index: index,
        visibleIDs: ["a", "stale"], previousCenterIndex: nil))
    #expect(first.visibleIDs == ["a"])
    #expect(first.lookaheadIDs == ["b", "c", "d"])
    let last = try #require(CatalogPreviewViewportPlan.make(index: index,
        visibleIDs: ["d"], previousCenterIndex: 0))
    #expect(last.lookaheadIDs == ["c", "b"])
    #expect(CatalogPreviewViewportPlan.make(index: index,
        visibleIDs: ["removed"], previousCenterIndex: nil) == nil)
    #expect(CatalogPreviewViewportPlan.make(index: index,
        visibleIDs: [], previousCenterIndex: nil) == nil)
    let large = CatalogPreviewViewportIndex(wallpaperIDs: (0..<100_000).map { "item-\($0)" })
    let middle = try #require(CatalogPreviewViewportPlan.make(index: large,
        visibleIDs: Set((50_000..<50_012).map { "item-\($0)" }), previousCenterIndex: 60_000))
    #expect(middle.lookaheadIDs.first == "item-49999")
    #expect(middle.protectedIDs.count == 28)
}

@Test @MainActor func downloadedScrollingDoesNotRewriteUnchangedLocalAudioMetadata() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let poster = root.appendingPathComponent("wallpaper.png")
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32))
    bitmap.bitmapData?.initialize(repeating: 255, count: 16)
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: poster)
    let cache = root.appendingPathComponent("audio.json")
    let metadata = CatalogAudioMetadata(provider: ScrollAudioOfflineProvider(),
        coordinator: CatalogTransferCoordinator(), cacheURL: cache)
    await metadata.inspectLocal(id: "saved", url: poster, source: "original")
    let original = try Data(contentsOf: cache)
    for _ in 0..<30 { await metadata.inspectLocal(id: "saved", url: poster, source: "original") }
    #expect(try Data(contentsOf: cache) == original)
    #expect(metadata.audio["saved"] == false)
    await metadata.inspectLocal(id: "saved", url: poster, source: "replacement")
    #expect(try Data(contentsOf: cache) != original)
    #expect(try String(contentsOf: cache).contains("replacement"))
    metadata.clear()
    #expect(!FileManager.default.fileExists(atPath: cache.path))
}
