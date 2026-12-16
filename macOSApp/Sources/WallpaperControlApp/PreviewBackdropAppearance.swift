import Foundation

/// What the video preview shows behind the controls right now.
enum PreviewBackdrop: Equatable, Sendable {
    /// The dark title gradient shown while nothing else can be drawn: no
    /// wallpaper, or a poster and video that are still loading.
    case placeholder
    case poster(URL)
    case stillImage(URL)
    /// A decoded video. The token changes with every new preview player.
    case video(token: UInt64)
}

/// The single source of truth for the interface appearance over the video
/// preview. It only ever applies an appearance measured from the backdrop
/// that is visible: a new poster, image or video is revealed together with
/// its own appearance, and nothing unmeasured can change the look.
struct PreviewBackdropAppearanceState: Equatable {
    private(set) var appearance: AdaptiveGlassAppearance = .emptyState
    private(set) var backdrop: PreviewBackdrop = .placeholder
    /// The wallpaper whose backdrops are being shown. Tone hysteresis applies
    /// only while it stays the same (for example from its poster to its
    /// video), never across a switch to another wallpaper.
    private(set) var selection: URL?
    /// The tone last measured for `selection`; the dark placeholder between
    /// two of its backdrops does not reset it.
    private var selectionTone: AdaptiveTextTone?

    /// Presents `backdrop`. `profile` is its measurement; nil means it could
    /// not be measured, in which case the current appearance is held rather
    /// than replaced by a guess.
    mutating func present(
        _ backdrop: PreviewBackdrop,
        profile: BackdropLuminanceProfile?,
        selection: URL?
    ) {
        if selection != self.selection {
            self.selection = selection
            selectionTone = nil
        }
        self.backdrop = backdrop

        if backdrop == .placeholder {
            appearance = .emptyState
            return
        }
        guard let profile else { return }
        appearance = AdaptiveContrastPolicy.appearance(for: profile, previousTone: selectionTone)
        selectionTone = appearance.textTone
    }
}
