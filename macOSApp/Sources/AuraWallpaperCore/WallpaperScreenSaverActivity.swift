import Darwin

/// Read-only visibility check. It never starts a saver or establishes a lock.
public enum WallpaperScreenSaverActivity {
    private static let running: (@convention(c) () -> Bool)? = {
        guard let handle = dlopen(WallpaperPlatformConstants.loginFrameworkPath, RTLD_NOW | RTLD_LOCAL),
              let symbol = dlsym(handle, "SACScreenSaverIsRunning") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) () -> Bool).self)
    }()

    static func isVisible(locked: Bool?, saverRunning: Bool?) -> Bool {
        locked == true || saverRunning == true
    }
    /// Whether macOS reports a running screen saver; nil when unknown.
    public static func saverIsRunning() -> Bool? { running?() }

    public static func currentIsVisible() -> Bool {
        if LockScreenSession.currentIsLocked() == true { return true }
        return running?() == true
    }
}
