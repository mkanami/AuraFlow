import AppKit
import Combine
import Foundation
import Testing
@testable import WallpaperControlApp

@Suite(.serialized)
@MainActor
struct CatalogPreviewImageLoaderTests {
    @Test func visibleCardSharesPrefetchAndDoesNotCancelTheOtherConsumer() async throws {
        let session = try makeSession()
        defer { session.invalidateAndCancel() }
        let source = url("hold-shared")
        let prefetch = CatalogPreviewImageLoader(session: session)
        prefetch.load(url: source, referer: nil, priority: .lookahead)
        try await eventually { PreviewImageURLProtocol.startedCount == 1 }
        let visible = CatalogPreviewImageLoader(session: session)
        visible.load(url: source, referer: nil)
        for _ in 0..<5 { await Task.yield() }
        prefetch.cancel()
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(PreviewImageURLProtocol.startedCount == 1)
        #expect(PreviewImageURLProtocol.stoppedCount == 0)
        visible.cancel()
        try await eventually { PreviewImageURLProtocol.stoppedCount == 1 }
    }

    @Test func nextRowsAreWarmedWithoutFetchingTheWholeCatalog() async throws {
        let session = try makeSession()
        defer { session.invalidateAndCancel() }
        let posters = CatalogPosterPrefetcher(session: session)
        defer { posters.cancel() }
        let wallpapers = (0..<100).map { index in
            CatalogWallpaper(id: "poster-\(index)", title: "Poster \(index)", category: "Anime",
                attribution: "Test", previewImageURL: url("poster-\(index)"), sourcePageURL: nil, sources: [])
        }
        posters.update(wallpapers: wallpapers)
        for wallpaper in wallpapers.prefix(4) { posters.setVisible(wallpaper.id, true) }
        try await eventually { PreviewImageURLProtocol.startedCount == 8 }
        // Visible rows have their own loader; lookahead warms just the next eight.
        let next = CatalogPreviewImageLoader(session: session)
        next.load(url: wallpapers[4].previewImageURL, referer: nil)
        try await eventually { next.image != nil }
        let cached = CatalogPreviewImageLoader(session: session)
        cached.load(url: wallpapers[4].previewImageURL, referer: nil)
        #expect(cached.image != nil)
        #expect(PreviewImageURLProtocol.startedCount == 8)
    }

    @Test func fastScrollingCancelsActiveAndQueuedImagesBeforeLoadingLatestCard() async throws {
        let session = try makeSession()
        defer { session.invalidateAndCancel() }
        let first = (0..<6).map { _ in CatalogPreviewImageLoader(session: session) }
        for (index, loader) in first.enumerated() {
            loader.load(url: url("hold-\(index)"), referer: nil)
        }
        try await eventually { PreviewImageURLProtocol.startedCount == 6 }

        let queued = (0..<12).map { _ in CatalogPreviewImageLoader(session: session) }
        for (index, loader) in queued.enumerated() {
            loader.load(url: url("queued-\(index)"), referer: nil)
        }
        // The first six requests deliberately never complete. New cards must
        // get permits through cancellation, rather than their 20-second timeout.
        for loader in queued + first { loader.cancel() }
        let latest = CatalogPreviewImageLoader(session: session)
        latest.load(url: url("latest"), referer: nil)
        try await eventually { latest.image != nil }
        try await eventually { PreviewImageURLProtocol.stoppedCount == 6 }
        #expect(PreviewImageURLProtocol.startedCount == 7)
        #expect((queued + first).allSatisfy { $0.image == nil })
    }

    @Test func changingSourceCancelsOldRequestAndPreservesNewImage() async throws {
        let session = try makeSession()
        defer { session.invalidateAndCancel() }
        let loader = CatalogPreviewImageLoader(session: session)
        loader.load(url: url("hold-old"), referer: nil)
        try await eventually { PreviewImageURLProtocol.startedCount == 1 }
        loader.load(url: url("replacement"), referer: nil)
        try await eventually { loader.image != nil && PreviewImageURLProtocol.stoppedCount == 1 }
        #expect(PreviewImageURLProtocol.startedCount == 2)
    }

    @Test func cachedImageDoesNotFlashEmptyOrFetchAgain() async throws {
        let session = try makeSession()
        defer { session.invalidateAndCancel() }
        let source = url("cached")
        let loader = CatalogPreviewImageLoader(session: session)
        loader.load(url: source, referer: nil)
        try await eventually { loader.image != nil }
        let original = try #require(loader.image)
        var emptyUpdates = 0
        let observation = loader.$image.dropFirst().sink { if $0 == nil { emptyUpdates += 1 } }
        defer { observation.cancel() }
        loader.load(url: source, referer: nil)
        #expect(loader.image === original)
        #expect(emptyUpdates == 0)
        #expect(PreviewImageURLProtocol.startedCount == 1)
    }

    @Test func releasingLoaderCancelsItsNetworkRequest() async throws {
        let session = try makeSession()
        defer { session.invalidateAndCancel() }
        var loader: CatalogPreviewImageLoader? = CatalogPreviewImageLoader(session: session)
        loader?.load(url: url("hold-released"), referer: nil)
        try await eventually { PreviewImageURLProtocol.startedCount == 1 }
        loader = nil
        try await eventually { PreviewImageURLProtocol.stoppedCount == 1 }
    }

    @Test func offscreenLoaderReleasesItsBitmapAndReusesTheBoundedCacheOnReturn() async throws {
        let session = try makeSession()
        defer { session.invalidateAndCancel() }
        let source = url("offscreen")
        let loader = CatalogPreviewImageLoader(session: session)
        loader.load(url: source, referer: nil)
        try await eventually { loader.image != nil }
        let bitmap = WeakReference(loader.image)
        loader.cancel()
        #expect(loader.image == nil, "Retained lazy-card state must not retain decoded images")
        #expect(bitmap.object != nil, "The shared cache still makes reverse scrolling instant")
        loader.load(url: source, referer: nil)
        #expect(loader.image === bitmap.object)
        #expect(PreviewImageURLProtocol.startedCount == 1)
        loader.cancel()
        CatalogPreviewImageLoader.clearCache()
        try await eventually { bitmap.object == nil }
    }

    @Test func cancellingCompletedImageCannotRepublishItAfterDisappearance() async throws {
        let session = try makeSession()
        defer { session.invalidateAndCancel() }
        let loader = CatalogPreviewImageLoader(session: session)
        loader.load(url: url("disappearing"), referer: nil)
        try await eventually { loader.image != nil }
        loader.cancel()
        try await Task.sleep(for: .milliseconds(50))
        #expect(loader.image == nil)
        loader.load(url: url("hold-returning"), referer: nil)
        try await eventually { PreviewImageURLProtocol.startedCount == 2 }
        loader.cancel()
        try await eventually { PreviewImageURLProtocol.stoppedCount == 1 }
        #expect(loader.image == nil)
    }

    @Test func continuousScrollCancelsStaleLookaheadBeforeScrollingStops() async throws {
        let session = try makeSession()
        defer { session.invalidateAndCancel() }
        let posters = CatalogPosterPrefetcher(session: session)
        defer { posters.cancel() }
        let wallpapers = (0..<100).map { index in
            CatalogWallpaper(id: "moving-\(index)", title: "Poster \(index)", category: "Anime",
                attribution: "Test", previewImageURL: url(index < 20 ? "hold-stale-\(index)" : "moving-\(index)"),
                sourcePageURL: nil, sources: [])
        }
        posters.update(wallpapers: wallpapers)
        for item in wallpapers.prefix(4) { posters.setVisible(item.id, true) }
        try await eventually { PreviewImageURLProtocol.startedCount == 6 }
        for item in wallpapers.prefix(4) { posters.setVisible(item.id, false) }
        posters.setVisible(wallpapers[50].id, true)
        posters.setVisible(wallpapers[51].id, true)
        var loadedDuringScroll = false
        for tick in 0..<40 {
            posters.setVisible(wallpapers[52].id, tick % 2 == 0)
            posters.setVisible(wallpapers[53].id, tick % 2 != 0)
            try await Task.sleep(for: .milliseconds(5))
            if PreviewImageURLProtocol.startedPaths.contains("moving-54") { loadedDuringScroll = true }
        }
        #expect(loadedDuringScroll, "Lookahead must advance during continuous appearance callbacks")
        #expect(PreviewImageURLProtocol.stoppedCount >= 6)
    }

    @Test func aPosterSeenOnceShowsFromDiskWithoutTheNetwork() async throws {
        let session = try makeSession()
        defer { session.invalidateAndCancel() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AuraPosters-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = CatalogPosterDiskCache(directory: directory)
        let source = url("from-disk")
        let first = CatalogPreviewImageLoader(session: session, diskCache: disk)
        first.load(url: source, referer: nil)
        try await eventually { first.image != nil }
        disk.flush()

        // A new launch starts with an empty memory cache.
        CatalogPreviewImageLoader.clearCache(disk: nil)
        let reopened = CatalogPreviewImageLoader(session: session, diskCache: disk)
        reopened.load(url: source, referer: nil)
        try await eventually { reopened.image != nil }
        #expect(PreviewImageURLProtocol.startedCount == 1)
        #expect(reopened.image?.size == first.image?.size)

        // Clearing the cache in Settings also clears the posters on disk.
        CatalogPreviewImageLoader.clearCache(disk: disk)
        let cleared = CatalogPreviewImageLoader(session: session, diskCache: disk)
        cleared.load(url: source, referer: nil)
        try await eventually { cleared.image != nil }
        #expect(PreviewImageURLProtocol.startedCount == 2)
    }

    @Test func posterDiskCacheStaysWithinItsLimit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AuraPosters-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = CatalogPosterDiskCache(directory: directory, byteLimit: 4_096)
        let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for index in 0..<80 {
            context.setFillColor(CGColor(srgbRed: Double(index % 7) / 7, green: Double(index % 5) / 5, blue: 0.4, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
            disk.store(try #require(context.makeImage()), for: url("limit-\(index)"))
        }
        disk.flush()
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
        let bytes = try files.reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        #expect(files.count < 80 && files.count > 0)
        #expect(bytes <= 4_096 + 40 * 2_048, "Only writes since the last trim may exceed the limit")
        #expect(disk.image(for: url("limit-79")) != nil, "The newest posters are kept")
    }

    private func makeSession() throws -> URLSession {
        CatalogPreviewImageLoader.clearCache()
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
            bytesPerRow: 8, bitsPerPixel: 32))
        bitmap.bitmapData?.initialize(repeating: 255, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        PreviewImageURLProtocol.reset(body: try #require(bitmap.representation(using: .png, properties: [:])))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PreviewImageURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func url(_ path: String) -> URL {
        URL(string: "https://preview-image.test/\(path)")!
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(condition(), "Preview request should finish or cancel promptly")
    }
}

private final class PreviewImageURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var body = Data()
    nonisolated(unsafe) private static var started = 0
    nonisolated(unsafe) private static var stopped = 0
    nonisolated(unsafe) private static var paths: [String] = []

    static var startedCount: Int {
        lock.lock(); defer { lock.unlock() }; return started
    }
    static var stoppedCount: Int {
        lock.lock(); defer { lock.unlock() }; return stopped
    }
    static var startedPaths: [String] {
        lock.lock(); defer { lock.unlock() }; return paths
    }
    static func reset(body: Data) {
        lock.lock(); defer { lock.unlock() }
        self.body = body; started = 0; stopped = 0; paths = []
    }
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "preview-image.test"
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        Self.started += 1
        Self.paths.append(request.url?.lastPathComponent ?? "")
        let body = Self.body
        Self.lock.unlock()
        guard request.url?.lastPathComponent.hasPrefix("hold-") != true,
              let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {
        if request.url?.lastPathComponent.hasPrefix("hold-") == true {
            Self.lock.lock(); Self.stopped += 1; Self.lock.unlock()
        }
    }
}
