import Combine
import Foundation

/// A small poster-only working set. It never resolves or downloads wallpaper
/// videos, and shares in-flight requests with visible image loaders.
@MainActor
final class CatalogPosterPrefetcher: ObservableObject {
    private let session: URLSession
    private var wallpapersByID: [String: CatalogWallpaper] = [:]
    private var index = CatalogPreviewViewportIndex(wallpaperIDs: [])
    private var visibleIDs: Set<String> = []
    private var previousCenter: Int?
    private var loaders: [URL: CatalogPreviewImageLoader] = [:]
    private var updateTask: Task<Void, Never>?

    init(session: URLSession = .shared) { self.session = session }
    deinit { updateTask?.cancel() }

    func update(wallpapers: [CatalogWallpaper]) {
        wallpapersByID = Dictionary(wallpapers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        index = CatalogPreviewViewportIndex(wallpaperIDs: wallpapers.map(\.id))
        visibleIDs = visibleIDs.filter { index.indicesByID[$0] != nil }
        previousCenter = nil
        schedule()
    }

    func setVisible(_ id: String, _ visible: Bool) {
        let changed = visible ? visibleIDs.insert(id).inserted : visibleIDs.remove(id) != nil
        guard changed else { return }
        schedule()
    }

    func cancel() {
        updateTask?.cancel()
        updateTask = nil
        for loader in loaders.values { loader.cancel() }
        loaders.removeAll()
        visibleIDs.removeAll()
        wallpapersByID.removeAll()
        index = CatalogPreviewViewportIndex(wallpaperIDs: [])
        previousCenter = nil
    }

    private func schedule() {
        // Throttle instead of debouncing: continuous scroll must still cancel
        // stale lookahead, or it can occupy all image permits until timeout.
        guard updateTask == nil else { return }
        updateTask = Task { [weak self] in
            // Coalesce a row's appearance callbacks and let visible posters
            // acquire their permits before speculative work starts.
            do { try await Task.sleep(nanoseconds: 30_000_000) } catch { return }
            self?.updateTask = nil
            self?.prepareLookahead()
        }
    }

    private func prepareLookahead() {
        let plan = CatalogPreviewViewportPlan.make(index: index,
            visibleIDs: visibleIDs, previousCenterIndex: previousCenter)
        previousCenter = plan?.centerIndex
        let ahead = (plan?.lookaheadIDs ?? []).prefix(12).compactMap { wallpapersByID[$0] }
        let urls = Set(ahead.compactMap(\.previewImageURL))
        for url in Array(loaders.keys) where !urls.contains(url) {
            loaders.removeValue(forKey: url)?.cancel()
        }
        for wallpaper in ahead {
            guard let url = wallpaper.previewImageURL, loaders[url] == nil else { continue }
            let loader = CatalogPreviewImageLoader(session: session)
            loaders[url] = loader
            loader.load(url: url, referer: wallpaper.sourcePageURL, priority: .lookahead)
        }
    }
}
