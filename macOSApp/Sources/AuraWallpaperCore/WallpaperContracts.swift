import AVFoundation
import Foundation

public enum WallpaperLoginRuntime: String, Codable, Sendable {
    case video, terminal, removed
}

public struct ControlConfig: Codable, Equatable, Sendable {
    public var video_path: String
    public var playback_speed: Double
    public var volume: Double?
    public var autostart: Bool?
    public var autostart_deferred_session_id: String?
    public var login_wallpaper_runtime: WallpaperLoginRuntime?
    public var blend_interpolation: Bool?
    public var pause_on_fullscreen: Bool?
    public var show_on_lock_screen: Bool?
    public var scale_mode: String?

    public init(
        video_path: String,
        playback_speed: Double,
        volume: Double? = 0,
        autostart: Bool? = false,
        blend_interpolation: Bool? = false,
        pause_on_fullscreen: Bool? = true,
        show_on_lock_screen: Bool? = true,
        scale_mode: String? = WallpaperScaleMode.fill.rawValue,
        autostart_deferred_session_id: String? = nil,
        login_wallpaper_runtime: WallpaperLoginRuntime? = nil
    ) {
        self.video_path = video_path
        self.playback_speed = playback_speed
        self.volume = volume
        self.autostart = autostart
        self.autostart_deferred_session_id = autostart_deferred_session_id
        self.login_wallpaper_runtime = login_wallpaper_runtime
        self.blend_interpolation = blend_interpolation
        self.pause_on_fullscreen = pause_on_fullscreen
        self.show_on_lock_screen = show_on_lock_screen
        self.scale_mode = scale_mode
    }

    /// A checkbox edit applies at the next login, not a later recovery tick
    /// or GUI reopen in this same session. Unknown identity must not start it.
    public func isAutostartDeferred(in sessionIdentifier: String?) -> Bool {
        guard let deferred = autostart_deferred_session_id else { return false }
        return sessionIdentifier == nil || deferred == sessionIdentifier
    }

    public static let defaultConfig = ControlConfig(
        video_path: "",
        playback_speed: 1.0,
        show_on_lock_screen: true
    )
}

public enum WallpaperRestoreStatus: String, Codable, Equatable, Sendable {
    case restored
    case notNeeded
    case failed
}

/// Media classification retained for the catalog's static-image playback path.
/// Lock Screen still follows the v1.3.1 video/screen-saver contract.
public enum WallpaperMediaKind: String, Codable, Equatable, Sendable {
    case motion
    case image

    public static func forURL(_ url: URL) -> WallpaperMediaKind {
        switch url.pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "bmp", "webp":
            return .image
        default:
            return .motion
        }
    }

    public var isStaticImage: Bool { self == .image }
}

/// The runtime that presents on the Lock Screen while another one keeps the
/// Desktop. No record means whichever runtime plays also owns the Lock
/// Screen, as when only one runs. The Terminal runtime reads the same file.
public enum LockScreenOwner: String, Codable, Equatable, Sendable {
    case video
    case terminal

    public static let fileName = "lock_screen_owner.json"
}

public struct LockScreenOwnerRecord: Codable, Equatable, Sendable {
    public var owner: LockScreenOwner
    public init(owner: LockScreenOwner) { self.owner = owner }
}

public struct ControlStatus: Codable, Equatable, Sendable {
    public var contract_version: Int?
    public var running: Bool
    public var config: ControlConfig
    public var pid: Int?
    public var autostart: Bool?
    public var paused: Bool?
    public var wallpaper_restored: Bool?
    public var wallpaper_restore_status: WallpaperRestoreStatus?
    public var wallpaper: String?
    public var health: DaemonHealth?
    public var lock_screen_only: Bool?
    /// The Lock Screen's video when it is not `config.video_path`: the
    /// Lock Screen-only source, or its own video beside the Desktop's.
    public var lock_screen_source: String?
    public var autostart_plist_exists: Bool?
    public var autostart_service_loaded: Bool?
    public var autostart_service_running: Bool?

    public init(
        contract_version: Int? = AuraWallpaperContract.statusVersion,
        running: Bool,
        config: ControlConfig,
        pid: Int? = nil,
        autostart: Bool? = nil,
        paused: Bool? = nil,
        wallpaper_restored: Bool? = nil,
        wallpaper_restore_status: WallpaperRestoreStatus? = nil,
        wallpaper: String? = nil,
        health: DaemonHealth? = nil,
        lock_screen_only: Bool? = nil,
        lock_screen_source: String? = nil,
        autostart_plist_exists: Bool? = nil,
        autostart_service_loaded: Bool? = nil,
        autostart_service_running: Bool? = nil
    ) {
        self.contract_version = contract_version
        self.running = running
        self.config = config
        self.pid = pid
        self.autostart = autostart
        self.paused = paused
        self.wallpaper_restored = wallpaper_restored
        self.wallpaper_restore_status = wallpaper_restore_status
        self.wallpaper = wallpaper
        self.health = health
        self.lock_screen_only = lock_screen_only
        self.lock_screen_source = lock_screen_source
        self.autostart_plist_exists = autostart_plist_exists
        self.autostart_service_loaded = autostart_service_loaded
        self.autostart_service_running = autostart_service_running
    }
}

public struct DaemonHealth: Codable, Equatable, Sendable {
    public var contract_version: Int?
    public var available: Bool?
    public var fresh: Bool?
    public var suspicious: Bool?
    public var reason: String?
    public var updated_at: Double?
    public var lag_seconds: Double?
    public var screens: Int?
    public var windows: Int?
    public var player_rate: Double?
    public var stall_events: Int?
    public var recovery_events: Int?
    public var consecutive_stall_polls: Int?
    public var paused: Bool?
    public var manual_paused: Bool?
    public var low_power_mode: Bool?
    public var auto_paused_for_low_power: Bool?
    public var pause_on_fullscreen: Bool?
    public var fullscreen_app_detected: Bool?
    public var auto_paused_for_fullscreen: Bool?
    public var lock_screen_enabled: Bool?
    public var session_inactive: Bool?
    public var lock_screen_preview_active: Bool?
    public var presentation_mode: String?
    public var lock_transition_count: Int?
    public var last_lock_transition_ms: Double?
    public var blend_interpolation_enabled: Bool?
    public var blend_interpolation_active: Bool?
    public var scale_mode: String?
    // Optional lifecycle diagnostics. Older agents and status files remain
    // decodable because these fields are not required for the core contract.
    public var visible_desktop_windows: Int?
    public var native_lock_state: String?
    public var active_source_signature: String?
    public var applied_operation_id: UInt64?
    public var active_generation: UInt64?
    public var audio_rate: Double?
    public var audio_time: Double?
    public var audio_paused_for_windows: Bool?
    public var visible_application_windows: Int?
    public var audio_prepared: Bool?
    public var effects: [WallpaperEffectsStatus]?

    public init(
        contract_version: Int? = AuraWallpaperContract.statusVersion,
        available: Bool? = nil,
        fresh: Bool? = nil,
        suspicious: Bool? = nil,
        reason: String? = nil,
        updated_at: Double? = nil,
        lag_seconds: Double? = nil,
        screens: Int? = nil,
        windows: Int? = nil,
        player_rate: Double? = nil,
        stall_events: Int? = nil,
        recovery_events: Int? = nil,
        consecutive_stall_polls: Int? = nil,
        paused: Bool? = nil,
        manual_paused: Bool? = nil,
        low_power_mode: Bool? = nil,
        auto_paused_for_low_power: Bool? = nil,
        pause_on_fullscreen: Bool? = nil,
        fullscreen_app_detected: Bool? = nil,
        auto_paused_for_fullscreen: Bool? = nil,
        lock_screen_enabled: Bool? = nil,
        session_inactive: Bool? = nil,
        lock_screen_preview_active: Bool? = nil,
        presentation_mode: String? = nil,
        lock_transition_count: Int? = nil,
        last_lock_transition_ms: Double? = nil,
        blend_interpolation_enabled: Bool? = nil,
        blend_interpolation_active: Bool? = nil,
        scale_mode: String? = nil,
        visible_desktop_windows: Int? = nil,
        native_lock_state: String? = nil,
        active_source_signature: String? = nil,
        applied_operation_id: UInt64? = nil,
        active_generation: UInt64? = nil,
        audio_rate: Double? = nil,
        audio_time: Double? = nil,
        audio_paused_for_windows: Bool? = nil,
        visible_application_windows: Int? = nil,
        audio_prepared: Bool? = nil,
        effects: [WallpaperEffectsStatus]? = nil
    ) {
        self.contract_version = contract_version
        self.available = available
        self.fresh = fresh
        self.suspicious = suspicious
        self.reason = reason
        self.updated_at = updated_at
        self.lag_seconds = lag_seconds
        self.screens = screens
        self.windows = windows
        self.player_rate = player_rate
        self.stall_events = stall_events
        self.recovery_events = recovery_events
        self.consecutive_stall_polls = consecutive_stall_polls
        self.paused = paused
        self.manual_paused = manual_paused
        self.low_power_mode = low_power_mode
        self.auto_paused_for_low_power = auto_paused_for_low_power
        self.pause_on_fullscreen = pause_on_fullscreen
        self.fullscreen_app_detected = fullscreen_app_detected
        self.auto_paused_for_fullscreen = auto_paused_for_fullscreen
        self.lock_screen_enabled = lock_screen_enabled
        self.session_inactive = session_inactive
        self.lock_screen_preview_active = lock_screen_preview_active
        self.presentation_mode = presentation_mode
        self.lock_transition_count = lock_transition_count
        self.last_lock_transition_ms = last_lock_transition_ms
        self.blend_interpolation_enabled = blend_interpolation_enabled
        self.blend_interpolation_active = blend_interpolation_active
        self.scale_mode = scale_mode
        self.visible_desktop_windows = visible_desktop_windows
        self.native_lock_state = native_lock_state
        self.active_source_signature = active_source_signature
        self.applied_operation_id = applied_operation_id
        self.active_generation = active_generation
        self.audio_rate = audio_rate
        self.audio_time = audio_time
        self.audio_paused_for_windows = audio_paused_for_windows
        self.visible_application_windows = visible_application_windows
        self.audio_prepared = audio_prepared
        self.effects = effects
    }
}

public enum WallpaperScaleMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case fill
    case fit
    case stretch

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fill:
            return "Fill"
        case .fit:
            return "Fit"
        case .stretch:
            return "Stretch"
        }
    }

    public var commandValue: String { rawValue }

    public var previewGravity: AVLayerVideoGravity {
        switch self {
        case .fill:
            return .resizeAspectFill
        case .fit:
            return .resizeAspect
        case .stretch:
            return .resize
        }
    }
}

public struct DaemonMetrics: Codable, Equatable, Sendable {
    public var contract_version: Int?
    public var updated_at: Double?
    public var running: Bool
    public var paused: Bool?
    public var pid: Int?
    public var daemon_pids: [Int]?
    public var process_count: Int?
    public var cpu_percent: Double?
    public var memory_mb: Double?
    public var virtual_memory_mb: Double?
    public var thread_count: Int?
    public var health: DaemonHealth?

    public init(
        contract_version: Int? = AuraWallpaperContract.statusVersion,
        updated_at: Double? = nil,
        running: Bool,
        paused: Bool? = nil,
        pid: Int? = nil,
        daemon_pids: [Int]? = nil,
        process_count: Int? = nil,
        cpu_percent: Double? = nil,
        memory_mb: Double? = nil,
        virtual_memory_mb: Double? = nil,
        thread_count: Int? = nil,
        health: DaemonHealth? = nil
    ) {
        self.contract_version = contract_version
        self.updated_at = updated_at
        self.running = running
        self.paused = paused
        self.pid = pid
        self.daemon_pids = daemon_pids
        self.process_count = process_count
        self.cpu_percent = cpu_percent
        self.memory_mb = memory_mb
        self.virtual_memory_mb = virtual_memory_mb
        self.thread_count = thread_count
        self.health = health
    }
}

public enum AuraWallpaperContract {
    public static let statusVersion = 3
}
