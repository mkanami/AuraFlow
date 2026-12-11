import Foundation
import Testing
@testable import WallpaperControlApp

@Test @MainActor
func catalogDetailWaitsForResolvedPreviewInsteadOfStreamingRemoteOriginal() {
    let mp4URL = URL(string: "https://example.com/preview.mp4")!
    let webMURL = URL(string: "https://example.com/preview.webm")!
    let wallpaper = previewTestWallpaper(sources: [mp4URL, webMURL])

    #expect(CatalogDetailMediaPreviewModel.immediatePreviewSource(for: wallpaper) == nil)
}

@Test @MainActor
func catalogDetailDoesNotStartRemoteNativeOriginalBeforeResolution() {
    let imageURL = URL(string: "https://example.com/poster.jpg")!
    let mp4URL = URL(string: "https://example.com/preview.mp4")!
    let wallpaper = previewTestWallpaper(sources: [imageURL, mp4URL])

    #expect(CatalogDetailMediaPreviewModel.immediatePreviewSource(for: wallpaper) == nil)
}

@Test @MainActor
func catalogDetailDoesNotTreatStaticImagesAsLivePreviews() {
    let wallpaper = previewTestWallpaper(
        sources: [URL(string: "https://example.com/poster.jpg")!]
    )

    #expect(CatalogDetailMediaPreviewModel.immediatePreviewSource(for: wallpaper) == nil)
}

@Test @MainActor
func catalogDetailKeepsFirstMovingWebRouteAfterItWins() async {
    let webMURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("catalog-preview.webm")
    let wallpaper = previewTestWallpaper(sources: [webMURL])
    let model = CatalogDetailMediaPreviewModel()

    await model.load(wallpaper)
    model.streamingPreviewDidStart(url: webMURL)
    model.streamingPreviewDidFail(url: webMURL, wallpaper: wallpaper)

    #expect(model.isVideoVisible)
    #expect(model.streamingVideoURL == webMURL)
    #expect(model.player == nil)
}

@Test @MainActor
func catalogDetailPreviewStartsAndKeepsPlayingWhileAWallpaperDownloads() async throws {
    let remote = try #require(URL(string: "https://media.example.test/during-download.webm"))
    let wallpaper = previewTestWallpaper(sources: [remote])
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AuraDetailPreview-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let pipeline = CatalogPreviewPipeline(resolver: nil, catalogDirectoryURL: directory)
    let model = CatalogDetailMediaPreviewModel(pipeline: pipeline)
    defer { model.stop() }

    // Opened while another wallpaper downloads.
    let other = await pipeline.beginForegroundDownload(for: "another-wallpaper")
    await model.load(wallpaper)
    for _ in 0..<200 where model.streamingVideoURL != remote { try await Task.sleep(nanoseconds: 10_000_000) }
    #expect(model.streamingVideoURL == remote, "A preview opened during a download must still start")
    await pipeline.endForegroundDownload(other)

    // Then its own download starts: the stream stays.
    let own = await pipeline.beginForegroundDownload(for: wallpaper.id)
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(model.streamingVideoURL == remote)
    await pipeline.endForegroundDownload(own)
}

private func previewTestWallpaper(sources: [URL]) -> CatalogWallpaper {
    CatalogWallpaper(
        id: "preview-test",
        title: "Preview Test",
        category: "Anime",
        attribution: "Test",
        previewImageURL: nil,
        sourcePageURL: URL(string: "https://example.com/wallpaper"),
        sources: sources.map { CatalogVideoSource(url: $0, width: 1920, height: 1080) }
    )
}
