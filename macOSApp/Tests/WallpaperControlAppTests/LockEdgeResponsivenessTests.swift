import Foundation
import Testing
import AuraWallpaperCore

/// A video on the Lock Screen alone leaves the agent and its native bridge
/// without a visible window. macOS napped them and delivered the lock edge
/// 0.4 to 1 s late, after loginwindow had chosen the Desktop picture over
/// the saver. Both now hold an activity that keeps them responsive while
/// still letting the Mac and its display sleep.
@Test func lockEdgeHelpersStayResponsiveWithoutKeepingTheMacAwake() {
    let options = LockEdgeResponsiveness.options
    #expect(options.contains(.latencyCritical))
    #expect(options.contains(.userInitiatedAllowingIdleSystemSleep))
    #expect(!options.contains(.idleSystemSleepDisabled))
    #expect(!options.contains(.idleDisplaySleepDisabled))
}
