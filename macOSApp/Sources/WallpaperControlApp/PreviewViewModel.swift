import AppKit
import AVKit
import Combine
import Foundation

struct WallpaperPreviewSeed: Codable, Equatable {
    let video_path: String
    let playback_speed: Double
    let scale_mode: String?
    let is_pending: Bool?

    init(
        video_path: String,
        playback_speed: Double,
        scale_mode: String?,
        is_pending: Bool? = nil
    ) {
        self.video_path = video_path
        self.playback_speed = playback_speed
        self.scale_mode = scale_mode
        self.is_pending = is_pending
    }
}

/// Presentation state for the wallpaper preview.
///
/// The application model still coordinates optimization and runtime commits,
/// while this object owns the values that describe what the preview displays.
@MainActor
final class PreviewViewModel: ObservableObject {
    private let previewStateURL: URL
    let audioPlayback: WallpaperPreviewAudioPlayback

    @Published var appliedVideoURL: URL? {
        didSet { if appliedVideoURL != oldValue { refreshBackdrop() } }
    }
    @Published var pendingVideoURL: URL? {
        didSet { if pendingVideoURL != oldValue { refreshBackdrop() } }
    }
    @Published var playbackSpeed: Double = 1.0
    @Published var player: AVPlayer?
    @Published var scaleMode: WallpaperScaleMode = .fill
    /// True once the current player has a decoded frame *and* its appearance
    /// has been measured: the video and its matching interface appearance
    /// are revealed in the same update.
    @Published private(set) var isPlayerReadyForDisplay = false
    @Published private(set) var posterURL: URL?
    @Published private(set) var posterRefererURL: URL?
    @Published private(set) var posterTitle = "Wallpaper Preview"
    /// The poster drawn by the preview. It is published together with its
    /// measurement, so it never appears under another backdrop's appearance.
    @Published private(set) var posterImage: NSImage?
    /// The interface appearance for whatever the preview shows right now.
    @Published private(set) var backdropAppearance: AdaptiveGlassAppearance = .emptyState

    private enum VideoMeasurement: Equatable {
        case measured(BackdropLuminanceProfile)
        case unavailable

        var profile: BackdropLuminanceProfile? {
            if case let .measured(profile) = self { return profile }
            return nil
        }
    }

    private struct StillImageKey: Hashable {
        let path: String
        let size: Int
        let modified: Date?
    }

    private let stillImageMeasurer: (URL) -> BackdropLuminanceProfile?
    private let posterLoaderFactory: @MainActor () -> CatalogPreviewImageLoader
    private(set) var videoToken: UInt64 = 0
    private var videoHasFrame = false
    private var videoMeasurement: VideoMeasurement?
    private var posterLoader: CatalogPreviewImageLoader?
    private var requestedPosterURL: URL?
    private var posterProfile: BackdropLuminanceProfile?
    private var stillImageProfiles: [StillImageKey: BackdropLuminanceProfile?] = [:]
    private var backdropState = PreviewBackdropAppearanceState()

    init(
        previewStateURL: URL,
        audioPlayback: WallpaperPreviewAudioPlayback? = nil,
        stillImageMeasurer: @escaping (URL) -> BackdropLuminanceProfile? = {
            AdaptiveContrastAnalyzer.measureSynchronously(url: $0)?.profile
        },
        posterLoaderFactory: @escaping @MainActor () -> CatalogPreviewImageLoader = { CatalogPreviewImageLoader() }
    ) {
        self.previewStateURL = previewStateURL
        self.audioPlayback = audioPlayback ?? WallpaperPreviewAudioPlayback()
        self.stillImageMeasurer = stillImageMeasurer
        self.posterLoaderFactory = posterLoaderFactory
    }

    /// The backdrop the preview draws behind the controls right now.
    var visibleBackdrop: PreviewBackdrop { backdropState.backdrop }

    // MARK: Video

    /// A new preview player replaces the old one. It stays hidden, and the
    /// current appearance stays, until its frame and measurement are ready.
    @discardableResult
    func beginVideo() -> UInt64 {
        videoToken &+= 1
        videoHasFrame = false
        videoMeasurement = nil
        refreshBackdrop()
        return videoToken
    }

    func setVideoFrameAvailable(_ available: Bool) {
        guard videoHasFrame != available else { return }
        videoHasFrame = available
        refreshBackdrop()
    }

    /// Records the measurement of the video shown by player `token`; nil
    /// means it could not be measured. Results for older players are ignored.
    func setVideoMeasurement(_ profile: BackdropLuminanceProfile?, token: UInt64) {
        guard token == videoToken else { return }
        videoMeasurement = profile.map(VideoMeasurement.measured) ?? .unavailable
        refreshBackdrop()
    }

    /// Lets a decoded video appear although its measurement is late. The
    /// current appearance is held until the measurement arrives.
    func revealVideoWithoutMeasurement(token: UInt64) {
        guard token == videoToken, videoMeasurement == nil else { return }
        videoMeasurement = .unavailable
        refreshBackdrop()
    }

    var isVideoMeasurementPending: Bool { videoMeasurement == nil }

    // MARK: Poster

    var selectedVideoURL: URL? {
        pendingVideoURL ?? appliedVideoURL
    }

    func selectPendingVideo(_ url: URL) {
        pendingVideoURL = url
    }

    func clearPendingVideo() {
        pendingVideoURL = nil
    }

    func setPoster(url: URL?, refererURL: URL?, title: String?) {
        if url != posterURL || refererURL != posterRefererURL {
            posterLoader?.cancel()
            requestedPosterURL = nil
            posterProfile = nil
            posterImage = nil
        }
        posterURL = url
        posterRefererURL = refererURL
        let normalizedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        posterTitle = normalizedTitle.isEmpty ? "Wallpaper Preview" : normalizedTitle
        refreshBackdrop()
    }

    /// Called by the preview when it is on screen, so posters are fetched
    /// only for a visible preview.
    func loadPosterIfNeeded() {
        guard let posterURL, requestedPosterURL != posterURL else { return }
        requestedPosterURL = posterURL
        let loader = posterLoader ?? makePosterLoader()
        loader.load(url: posterURL, referer: posterRefererURL)
    }

    /// Publishes a loaded poster together with its measurement.
    func posterDidLoad(_ image: NSImage?, for url: URL?) {
        guard let url, url == posterURL, url == requestedPosterURL else { return }
        posterProfile = image.flatMap { AdaptiveContrastAnalyzer.profile(for: $0) }
        posterImage = image
        refreshBackdrop()
    }

    private func makePosterLoader() -> CatalogPreviewImageLoader {
        let loader = posterLoaderFactory()
        loader.onImageChange = { [weak self] image, url in
            self?.posterDidLoad(image, for: url)
        }
        posterLoader = loader
        return loader
    }

    // MARK: Backdrop

    private func stillImageProfile(for url: URL) -> BackdropLuminanceProfile? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let key = StillImageKey(path: url.standardizedFileURL.path, size: values?.fileSize ?? -1,
                                modified: values?.contentModificationDate)
        if let cached = stillImageProfiles[key] { return cached }
        let profile = stillImageMeasurer(url)
        if stillImageProfiles.count > 32 { stillImageProfiles.removeAll() }
        stillImageProfiles[key] = profile
        return profile
    }

    /// Resolves what the preview shows and publishes the matching appearance
    /// in the same update as the content itself.
    private func refreshBackdrop() {
        let reveal = videoHasFrame && videoMeasurement != nil
        let backdrop: PreviewBackdrop
        let profile: BackdropLuminanceProfile?
        if let url = selectedVideoURL, WallpaperMediaKind.forURL(url).isStaticImage {
            backdrop = .stillImage(url.standardizedFileURL)
            profile = stillImageProfile(for: url)
        } else if reveal {
            backdrop = .video(token: videoToken)
            profile = videoMeasurement?.profile
        } else if posterImage != nil, let posterURL {
            backdrop = .poster(posterURL)
            profile = posterProfile
        } else {
            backdrop = .placeholder
            profile = nil
        }

        if isPlayerReadyForDisplay != reveal {
            isPlayerReadyForDisplay = reveal
        }
        backdropState.present(backdrop, profile: profile, selection: selectedVideoURL?.standardizedFileURL)
        if backdropAppearance != backdropState.appearance {
            backdropAppearance = backdropState.appearance
        }
    }

    func loadSavedSeed() -> WallpaperPreviewSeed? {
        guard let data = try? Data(contentsOf: previewStateURL) else { return nil }
        return try? JSONDecoder().decode(WallpaperPreviewSeed.self, from: data)
    }

    func loadStartupSeed(from appSupportURL: URL) -> WallpaperPreviewSeed? {
        let configURL = appSupportURL.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: configURL),
              let config = try? JSONDecoder().decode(ControlConfig.self, from: data),
              !config.video_path.isEmpty
        else {
            return nil
        }
        return WallpaperPreviewSeed(
            video_path: config.video_path,
            playback_speed: config.playback_speed,
            scale_mode: config.scale_mode,
            is_pending: false
        )
    }

    func saveSeed(
        for videoURL: URL,
        playbackSpeed: Double,
        scaleMode: WallpaperScaleMode,
        isPending: Bool? = false
    ) {
        let normalizedURL = videoURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: normalizedURL.path) else { return }
        let seed = WallpaperPreviewSeed(
            video_path: normalizedURL.path,
            playback_speed: playbackSpeed,
            scale_mode: scaleMode.rawValue,
            is_pending: isPending
        )
        do {
            try FileManager.default.createDirectory(
                at: previewStateURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(seed).write(to: previewStateURL, options: .atomic)
        } catch {
            // Preview persistence is best-effort and must not block playback.
        }
    }

    static func validPreviewURL(for seed: WallpaperPreviewSeed) -> URL? {
        let path = seed.video_path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard let values = try? url.resourceValues(forKeys: [
            .isRegularFileKey,
            .isReadableKey,
        ]),
        values.isRegularFile == true,
        values.isReadable != false
        else {
            return nil
        }
        return url
    }
}
