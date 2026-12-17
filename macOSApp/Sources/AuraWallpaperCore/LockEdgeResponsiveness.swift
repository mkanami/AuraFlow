import Foundation

/// Keeps a helper that presents on the Lock Screen out of App Nap.
///
/// A helper with no visible window, such as the video agent and its native
/// bridge while a wallpaper plays on the Lock Screen alone, is napped by
/// macOS: its lock-shield signal and saver start were delivered 0.4 to 1 s
/// late. loginwindow decides between the running saver and the Desktop
/// picture about 0.15 s after the shield, so a napped helper always lost and
/// the Lock Screen showed the user's own picture. Idle system sleep and
/// display sleep stay allowed.
public enum LockEdgeResponsiveness {
    public static let options: ProcessInfo.ActivityOptions = [
        .userInitiatedAllowingIdleSystemSleep,
        .latencyCritical,
    ]

    /// Holds the activity for the rest of the process's life.
    @discardableResult
    public static func beginForProcessLifetime(reason: String) -> NSObjectProtocol {
        let token = ProcessInfo.processInfo.beginActivity(options: options, reason: reason)
        retained.withLock { $0.append(token) }
        return token
    }

    private static let retained = NSLockedTokens()
}

/// Keeps the activity tokens alive; ending a token ends its activity.
final class NSLockedTokens: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []
    func withLock(_ body: (inout [NSObjectProtocol]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&tokens)
    }
}
