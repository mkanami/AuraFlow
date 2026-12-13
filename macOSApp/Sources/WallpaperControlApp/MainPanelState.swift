import Foundation

/// The one action the main panel emphasizes for the current state.
enum MainPanelPrimaryAction: Equatable {
    case setWallpaper
    case apply
    case pause
    case resume

    var title: String {
        switch self {
        case .setWallpaper: return "Set Wallpaper"
        case .apply: return "Apply"
        case .pause: return "Pause"
        case .resume: return "Resume"
        }
    }

    var systemImage: String {
        switch self {
        case .setWallpaper: return "checkmark.circle.fill"
        case .apply: return "arrow.triangle.2.circlepath"
        case .pause: return "pause.fill"
        case .resume: return "play.fill"
        }
    }

    var help: String {
        switch self {
        case .setWallpaper: return "Play this wallpaper on the Desktop and Lock Screen"
        case .apply: return "Replace the playing wallpaper with the one in the preview"
        case .pause: return "Pause the wallpaper on its current frame"
        case .resume: return "Continue playing the wallpaper"
        }
    }
}

/// Where the secondary button sends the wallpaper.
enum MainPanelDestination: Equatable {
    case lockScreenOnly
    case desktopAndLockScreen

    func title(compact: Bool) -> String {
        switch self {
        case .lockScreenOnly: return compact ? "Lock Only" : "Lock Screen Only"
        case .desktopAndLockScreen: return compact ? "Desktop" : "Desktop + Lock"
        }
    }

    var systemImage: String {
        switch self {
        case .lockScreenOnly: return "lock.display"
        case .desktopAndLockScreen: return "desktopcomputer"
        }
    }

    var help: String {
        switch self {
        case .lockScreenOnly: return "Play the wallpaper only on the Lock Screen and keep your Desktop as it is"
        case .desktopAndLockScreen: return "Play the wallpaper on the Desktop and the Lock Screen"
        }
    }
}

enum NowPlayingPhase: Equatable {
    case none
    case preview
    case playing
    case paused
    case working
}

/// One line answering “what is playing, and where?”
struct NowPlayingSummary: Equatable {
    var title: String
    var detail: String
    var phase: NowPlayingPhase
}
