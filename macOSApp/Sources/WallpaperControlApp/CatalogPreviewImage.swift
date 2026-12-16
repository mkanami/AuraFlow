import AppKit
import Combine
import Foundation
import ImageIO
import SwiftUI

// Posters are small and most hosts serve them over one HTTP/2 connection, so
// six at a time fill a screen of cards about twice as fast as three.
private let catalogPreviewImageLoadLimiter = CatalogPreviewPermitPool(limit: 6)

struct CatalogPreviewImage: View {
    let url: URL?
    let title: String
    let referer: URL?
    var contentMode: ContentMode = .fill
    var fallbackURL: URL? = nil
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance
    @StateObject private var loader = CatalogPreviewImageLoader()

    var body: some View {
        Group {
            if let image = loader.image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                previewFallback
            }
        }
        .task(id: cacheKey) {
            loader.load(url: url, fallbackURL: fallbackURL, referer: referer)
        }
        .onDisappear {
            loader.cancel()
        }
    }

    private var cacheKey: String {
        [
            url?.absoluteString ?? "nil",
            fallbackURL?.absoluteString ?? "nil",
            referer?.absoluteString ?? "nil",
        ].joined(separator: "|")
    }

    private var previewFallback: some View {
        CatalogPreviewPlaceholder(title: title)
    }
}

/// The dark title gradient shown before a poster or video can be drawn.
/// `PreviewBackdrop.placeholder` stands for it: it is always dark, so the
/// interface keeps its light-text appearance over it.
struct CatalogPreviewPlaceholder: View {
    let title: String
    @Environment(\.adaptiveGlassAppearance) private var adaptiveGlassAppearance

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.blue.opacity(0.55), Color.cyan.opacity(0.35), Color.indigo.opacity(0.45)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(adaptiveGlassAppearance.centerTextTone.primaryTextColor)
                .padding(8)
                .lineLimit(2)
        }
    }
}

@MainActor
final class CatalogPreviewImageLoader: ObservableObject {
    @Published private(set) var image: NSImage? {
        didSet { if image !== oldValue { onImageChange?(image, requestedURL) } }
    }
    /// Called synchronously, in the same update, whenever `image` changes.
    var onImageChange: ((NSImage?, URL?) -> Void)?
    private(set) var requestedURL: URL?

    private final class DecodedPreview: @unchecked Sendable {
        let image: NSImage
        let cost: Int
        let thumbnail: CGImage?
        init(image: NSImage, cost: Int, thumbnail: CGImage? = nil) {
            self.image = image; self.cost = cost; self.thumbnail = thumbnail
        }
    }

    private static let cache: NSCache<NSURL, DecodedPreview> = {
        let cache = NSCache<NSURL, DecodedPreview>()
        cache.countLimit = 120
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()
    private var task: Task<Void, Never>?
    private let session: URLSession
    private let diskCache: CatalogPosterDiskCache?

    init(session: URLSession = .shared, diskCache: CatalogPosterDiskCache? = .shared) {
        self.session = session
        self.diskCache = diskCache
    }

    deinit { task?.cancel() }

    static func clearCache(disk: CatalogPosterDiskCache? = .shared) {
        cache.removeAllObjects()
        disk?.removeAll()
    }

    func load(url: URL?, fallbackURL: URL? = nil, referer: URL?, priority: CatalogPreviewPriority = .visible) {
        task?.cancel()
        task = nil
        requestedURL = url
        guard let url else {
            image = nil
            return
        }

        if let cached = Self.cache.object(forKey: url as NSURL) {
            image = cached.image
            return
        }

        if let fallbackURL,
           let cachedFallback = Self.cache.object(forKey: fallbackURL as NSURL) {
            image = cachedFallback.image
        } else {
            image = nil
        }

        let session = session, diskCache = diskCache
        task = Task { [weak self] in
            let decoded = await Self.sharedImage(url: url, referer: referer, session: session,
                diskCache: diskCache, priority: priority)
            guard !Task.isCancelled, let decoded else { return }
            self?.image = decoded.image
        }
    }

    private struct ImageRequest {
        let generation: UUID
        let fetch: Task<DecodedPreview?, Never>
        var waiters: [UUID: CheckedContinuation<DecodedPreview?, Never>]
    }
    private static var requests: [URL: ImageRequest] = [:]

    private static func sharedImage(url: URL, referer: URL?, session: URLSession,
                                    diskCache: CatalogPosterDiskCache?,
                                    priority: CatalogPreviewPriority) async -> DecodedPreview? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let waiter = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                if var existing = requests[url] {
                    existing.waiters[waiter] = continuation
                    requests[url] = existing
                    Task { await catalogPreviewImageLoadLimiter.promote(key: url.absoluteString, to: priority) }
                } else {
                    startRequest(url: url, referer: referer, session: session, diskCache: diskCache,
                        priority: priority, waiter: waiter, continuation: continuation)
                }
            }
        } onCancel: {
            Task { @MainActor in cancelWaiter(waiter, url: url) }
        }
    }

    private static func cancelWaiter(_ id: UUID, url: URL) {
        guard var request = requests[url], let waiter = request.waiters.removeValue(forKey: id) else { return }
        if request.waiters.isEmpty {
            requests.removeValue(forKey: url)
            request.fetch.cancel()
        } else {
            requests[url] = request
        }
        waiter.resume(returning: nil)
    }

    private static func startRequest(url: URL, referer: URL?, session: URLSession,
        diskCache: CatalogPosterDiskCache?, priority: CatalogPreviewPriority, waiter: UUID,
        continuation: CheckedContinuation<DecodedPreview?, Never>) {
        let generation = UUID()
        let fetch = Task.detached(priority: .utility) { () -> DecodedPreview? in
            // A poster seen before needs neither the network nor a permit.
            if !url.isFileURL, let thumbnail = diskCache?.image(for: url) {
                return DecodedPreview(image: NSImage(cgImage: thumbnail, size: .zero),
                    cost: max(thumbnail.width * thumbnail.height * 4, 1))
            }
            do {
                try await catalogPreviewImageLoadLimiter.acquire(priority: priority, key: url.absoluteString)
            } catch { return nil }
            let decoded: DecodedPreview?
            do {
                try Task.checkCancellation()
                if url.isFileURL {
                    let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                    try Task.checkCancellation()
                    decoded = Self.decodePreviewImage(data: data)
                } else {
                    var request = URLRequest(url: url)
                    request.timeoutInterval = 20
                    request.setValue("AuraFlow/1.1", forHTTPHeaderField: "User-Agent")
                    request.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
                    if let referer {
                        request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
                    }
                    let (data, response) = try await session.data(for: request)
                    try Task.checkCancellation()
                    if let httpResponse = response as? HTTPURLResponse,
                       (200...299).contains(httpResponse.statusCode) {
                        decoded = Self.decodePreviewImage(data: data)
                        if let thumbnail = decoded?.thumbnail { diskCache?.store(thumbnail, for: url) }
                    } else {
                        decoded = nil
                    }
                }
            } catch { decoded = nil }
            await catalogPreviewImageLoadLimiter.release()
            return decoded
        }

        requests[url] = ImageRequest(generation: generation, fetch: fetch, waiters: [waiter: continuation])
        Task {
            let decoded = await fetch.value
            guard requests[url]?.generation == generation,
                  let request = requests.removeValue(forKey: url) else { return }
            if let decoded {
                cache.setObject(decoded, forKey: url as NSURL, cost: decoded.cost)
            }
            for waiter in request.waiters.values { waiter.resume(returning: decoded) }
        }
    }

    nonisolated private static func decodePreviewImage(data: Data) -> DecodedPreview? {
        let sourceOptions: CFDictionary = [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary

        if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) {
            let thumbnailOptions: CFDictionary = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                // Catalog cards are rendered at roughly 220×96 points. Keeping
                // the decoded bitmap close to the display size prevents a dozen
                // oversized 1080p thumbnails from competing with scrolling.
                kCGImageSourceThumbnailMaxPixelSize: 512,
            ] as CFDictionary

            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) {
                let image = NSImage(cgImage: cgImage, size: .zero)
                let cost = max(cgImage.width * cgImage.height * 4, 1)
                return DecodedPreview(image: image, cost: cost, thumbnail: cgImage)
            }
        }

        guard let image = NSImage(data: data) else {
            return nil
        }
        return DecodedPreview(image: image, cost: 4 * 1024 * 1024)
    }

    func cancel() {
        task?.cancel()
        task = nil
        // Lazy containers may retain a disappeared card's StateObject. The
        // shared, cost-limited cache must own its bitmap while it is offscreen.
        // load() restores cached images synchronously when the card returns.
        image = nil
    }
}
