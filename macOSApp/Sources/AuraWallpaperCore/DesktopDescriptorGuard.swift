import Foundation
import os

private let desktopGuardLogger = Logger(subsystem: "com.andrijvergeles.auraflow", category: "DesktopDescriptorGuard")

/// The user's complete native Desktop descriptors, taken before a runtime
/// switch that stops and restarts WallpaperAgent.
///
/// WallpaperAgent can flush its "default" placeholder on the way out. When
/// that happens during a switch, `restoreReplacedDesktops` puts back exactly
/// the descriptor that was there (appearance and options included). It never
/// substitutes another wallpaper, and it leaves a route alone when its
/// Desktop holds anything other than the placeholder: a new user choice or
/// AuraFlow's own route.
public struct DesktopDescriptorSnapshot: @unchecked Sendable {
    public let storeURL: URL
    /// Route path → key ("Desktop" or "Linked") → descriptor.
    let modes: [String: [String: Any]]

    public var isEmpty: Bool { modes.isEmpty }

    public static func capture(
        storeURL: URL = WallpaperPlatformConstants.wallpaperStoreURL(
            homeURL: FileManager.default.homeDirectoryForCurrentUser
        )
    ) -> DesktopDescriptorSnapshot? {
        guard let data = try? Data(contentsOf: storeURL),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        var modes: [String: [String: Any]] = [:]
        _ = DesktopRouteWalker.map(root) { path, route in
            for key in ["Linked", "Desktop"] {
                if let mode = route[key], WallpaperDesktopSupport.isUserWallpaperMode(mode) {
                    modes[path, default: [:]][key] = mode
                }
            }
            return route
        }
        return DesktopDescriptorSnapshot(storeURL: storeURL, modes: modes)
    }

    /// The store with each placeholder Desktop replaced by the saved
    /// descriptor, or nil when nothing was replaced.
    func repairedStore(_ data: Data) throws -> Data? {
        guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        var changed = false
        let updated = DesktopRouteWalker.map(root) { path, route in
            guard let saved = modes[path], let original = saved["Linked"] ?? saved["Desktop"] else { return route }
            var result = route
            if let linked = route["Linked"] {
                guard WallpaperDesktopSupport.isPlaceholderWallpaperMode(linked) else { return route }
                result["Linked"] = saved["Linked"] ?? original
            } else if let desktop = route["Desktop"] {
                guard WallpaperDesktopSupport.isPlaceholderWallpaperMode(desktop) else { return route }
                result["Desktop"] = saved["Desktop"] ?? original
            } else {
                return route
            }
            changed = true
            return result
        }
        guard changed else { return nil }
        return try PropertyListSerialization.data(fromPropertyList: updated, format: .binary, options: 0)
    }

    /// Puts back every Desktop descriptor WallpaperAgent replaced with its
    /// placeholder since `capture`. Returns true when the store changed.
    @discardableResult
    public func restoreReplacedDesktops() throws -> Bool {
        try restoreReplacedDesktops(
            stopWallpaperAgent: {
                try LiveScreenSaverStoreCoordinator.restartWallpaperAgent(stopOnly: true, resetScreenSaver: false)
            },
            startWallpaperAgent: {
                try LiveScreenSaverStoreCoordinator.restartWallpaperAgent(stopOnly: false, resetScreenSaver: false)
            }
        )
    }

    @discardableResult
    public func restoreReplacedDesktops(
        stopWallpaperAgent: () throws -> Void,
        startWallpaperAgent: () throws -> Void
    ) throws -> Bool {
        guard !modes.isEmpty,
              let current = try? Data(contentsOf: storeURL),
              try repairedStore(current) != nil
        else { return false }
        // WallpaperAgent does not reload an externally edited store and
        // rewrites it on exit: stop it, repair what it left, start it again.
        try stopWallpaperAgent()
        var restored = false
        do {
            let flushed = try Data(contentsOf: storeURL)
            if let repaired = try repairedStore(flushed) {
                try repaired.write(to: storeURL, options: .atomic)
                restored = true
            }
        } catch {
            try? startWallpaperAgent()
            throw error
        }
        try startWallpaperAgent()
        if restored {
            desktopGuardLogger.notice("Restored the user's Desktop wallpaper after WallpaperAgent replaced it with its placeholder")
        }
        return restored
    }
}

/// Visits every wallpaper route the system store can hold.
enum DesktopRouteWalker {
    static func map(_ root: [String: Any], _ transform: (String, [String: Any]) -> [String: Any]) -> [String: Any] {
        var result = root
        for key in ["AllSpacesAndDisplays", "SystemDefault"] {
            if let route = result[key] as? [String: Any] { result[key] = transform(key, route) }
        }
        if let displays = result["Displays"] as? [String: Any] {
            result["Displays"] = mapDisplays(displays, prefix: "Displays") { transform($0, $1) }
        }
        if let spaces = result["Spaces"] as? [String: Any] {
            var updated = spaces
            for (spaceID, value) in spaces {
                guard var space = value as? [String: Any] else { continue }
                if let route = space["Default"] as? [String: Any] {
                    space["Default"] = transform("Spaces.\(spaceID).Default", route)
                }
                if let displays = space["Displays"] as? [String: Any] {
                    space["Displays"] = mapDisplays(displays, prefix: "Spaces.\(spaceID).Displays") { transform($0, $1) }
                }
                updated[spaceID] = space
            }
            result["Spaces"] = updated
        }
        return result
    }

    private static func mapDisplays(
        _ displays: [String: Any], prefix: String, _ transform: (String, [String: Any]) -> [String: Any]
    ) -> [String: Any] {
        var updated = displays
        for (displayID, value) in displays {
            guard let route = value as? [String: Any] else { continue }
            updated[displayID] = transform("\(prefix).\(displayID)", route)
        }
        return updated
    }
}
