import AppKit
import AuraTerminalWallpaperCore
import Foundation
import ImageIO
import Testing
@testable import AuraTerminalWallpaperAgent

@Test func aLockScreenProgramSurvivesRelaunchAndIsDroppedWhereItCannotPlay() throws {
    var config = TerminalWallpaperConfig(command: .init(executable: "/bin/sh", arguments: ["-c", "desktop"]))
    config.lockScreenProgram = TerminalLockScreenProgram(
        TerminalWallpaperConfig(command: .init(executable: "/bin/sh", arguments: ["-c", "lock"])))
    let restored = try JSONDecoder().decode(TerminalWallpaperConfig.self, from: JSONEncoder().encode(config)).normalized()
    #expect(restored.lockScreenProgram?.command.arguments == ["-c", "lock"])
    #expect(restored.lockScreenProgramConfig?.behavior.lockScreenOnly == true)
    #expect(restored.lockScreenCommand.arguments == ["-c", "lock"])
    #expect(!restored.lockScreenSharesDesktop, "The Desktop route keeps the user's wallpaper under another animation")
    var plain = restored
    plain.lockScreenProgram = nil
    #expect(plain.lockScreenSharesDesktop)
    // An older config has none.
    let old = try JSONDecoder().decode(TerminalWallpaperConfig.self,
        from: JSONEncoder().encode(TerminalWallpaperConfig.defaultConfig))
    #expect(old.lockScreenProgram == nil)
    // The Desktop's own program, or a Lock Screen-only Desktop, needs none.
    var same = config
    same.lockScreenProgram = TerminalLockScreenProgram(config)
    #expect(same.normalized().lockScreenProgram == nil)
    var lockOnly = config
    lockOnly.behavior.lockScreenOnly = true
    #expect(lockOnly.normalized().lockScreenProgram == nil && !lockOnly.lockScreenSharesDesktop)
}

/// One helper plays the Desktop program on the Desktop and another program on
/// the Lock Screen. The Lock Screen shows only the second program through
/// manual and idle locks, delayed or missing notifications, sleep, wake and
/// unlock; the Desktop program never restarts.
@Suite(.serialized)
struct TerminalLockScreenProgramTests {
    @Test(arguments: ["manual", "os-idle", "missing-notification", "delayed-notification"])
    @MainActor func theLockScreenShowsItsOwnProgramThroughLocksSleepWakeAndUnlock(scenario: String) async throws {
        _ = NSApplication.shared
        let screens = NSScreen.screens
        try #require(!screens.isEmpty)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TerminalLockProgram-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = TerminalWallpaperRuntimeStore(appSupportURL: root.appendingPathComponent("terminal-wallpaper"),
            launchAgentURL: root.appendingPathComponent("LaunchAgents/test.plist"))
        let render = TerminalRenderConfiguration(pixelMode: .fixed, fixedWidth: 320, fixedHeight: 240,
                                                 columns: 20, rows: 4, maxFPS: 15)
        func program(_ marker: String, color: Int) -> TerminalCommandConfiguration {
            .init(executable: "/bin/sh", arguments: ["-c",
                "printf x >> \(marker); n=0; while :; do printf '\\033[\(color)m\\033[H%-80s' \"frame $n\"; n=$((n+1)); sleep 0.05; done"],
                workingDirectory: root.path)
        }
        var config = TerminalWallpaperConfig(command: program("desktop-starts", color: 41), render: render,
            behavior: .init(allDisplays: false, pauseOnFullscreen: false))
        config.lockScreenProgram = TerminalLockScreenProgram(
            TerminalWallpaperConfig(command: program("lock-starts", color: 44), render: render))
        try store.saveConfig(config.normalized())
        var availableScreens = screens
        var desktopOrders = 0
        let agent = TerminalWallpaperAgentDelegate(configurationURL: store.configURL, managesLockScreenPresentation: false,
            screensProvider: { availableScreens }, desktopWindowPresenter: { _ in desktopOrders += 1 })
        var locked: Bool? = false
        var saverRunning = false
        var saverStarts = 0
        var preparations: [Bool] = []
        let presentation = TerminalLockScreenPresentation(sessionIsLocked: { locked }, screenSaverIsRunning: { saverRunning },
            startScreenSaver: { saverStarts += 1; return 0 }, presentationPreparer: { active, _ in preparations.append(active) },
            routeRecovery: { false }, restoreUserDesktop: {})
        var playbackActivity: [Bool] = []
        presentation.onLockStateChange = {
            playbackActivity.append($0)
            agent.lockScreenStateChanged($0)
        }
        defer {
            presentation.stop()
            agent.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification))
            try? FileManager.default.removeItem(at: root)
        }
        agent.applicationDidFinishLaunching(.init(name: NSApplication.didFinishLaunchingNotification))
        presentation.start()
        func until(line: Int = #line, _ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(terminalTestWaitLimit)
            while !condition() {
                let expired = Date() >= deadline
                try #require(!expired, "Waiting at line \(line), Lock Screen colors: \(String(describing: lockFrameColors()))")
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        func lockFrameColors() -> (red: Int, blue: Int)? {
            guard let source = CGImageSourceCreateWithURL(store.lockScreenFrameURL as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return dominantColors(image)
        }
        try await until { store.loadSharedFrameDescriptor() != nil && store.loadLockScreenHeartbeat() != nil }
        try await until { desktopOrders > 0 }
        let desktopChild = try #require(store.loadHealth()?.childPID)
        if scenario == "os-idle" {
            saverRunning = true
            presentation.handleScreenSaverNotification(true)
            try await until { playbackActivity.last == true }
            #expect(preparations.last == false, "The idle saver is still an unlocked presentation")
            #expect(saverStarts == 0, "An idle saver never authorizes locking an unlocked Mac")
        }
        locked = true
        if scenario == "manual" || scenario == "os-idle" { presentation.handleLockNotification(true) }
        else { presentation.pollSession() }
        try await until { preparations.last == true }
        if scenario == "delayed-notification" { presentation.handleLockNotification(true) }
        try await until { (lockFrameColors()?.blue ?? 0) > 0 }
        #expect(lockFrameColors()?.red == 0, "The Desktop program never reaches the Lock Screen")

        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        availableScreens = []
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        let previousSurface = store.loadSharedFrameDescriptor()
        #expect(previousSurface != nil)
        availableScreens = screens
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await until { store.loadSharedFrameDescriptor() != previousSurface }
        try await until { (lockFrameColors()?.blue ?? 0) > 0 }
        #expect(lockFrameColors()?.red == 0)

        saverRunning = false
        locked = false
        presentation.handleLockNotification(false)
        presentation.handleScreenSaverNotification(false)
        presentation.pollSession()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        try await until { preparations.last == false }
        #expect(store.loadHealth()?.childPID == desktopChild)
        #expect(try String(contentsOf: root.appendingPathComponent("desktop-starts"), encoding: .utf8) == "x",
                "The Desktop program never restarts for the Lock Screen")
        #expect(try String(contentsOf: root.appendingPathComponent("lock-starts"), encoding: .utf8) == "x")
    }

    /// Choosing, changing and removing the Lock Screen program never restarts
    /// the Desktop program; without one the Desktop program feeds the Lock
    /// Screen again. Launch at Login changes neither.
    @Test @MainActor func theLockScreenProgramChangesInPlace() async throws {
        _ = NSApplication.shared
        let screens = NSScreen.screens
        try #require(!screens.isEmpty)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TerminalLockProgramChange-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = TerminalWallpaperRuntimeStore(appSupportURL: root.appendingPathComponent("terminal-wallpaper"),
            launchAgentURL: root.appendingPathComponent("LaunchAgents/test.plist"))
        let render = TerminalRenderConfiguration(pixelMode: .fixed, fixedWidth: 320, fixedHeight: 240,
                                                 columns: 20, rows: 4, maxFPS: 15)
        func program(_ marker: String, color: Int) -> TerminalCommandConfiguration {
            .init(executable: "/bin/sh", arguments: ["-c",
                "printf x >> \(marker); n=0; while :; do printf '\\033[\(color)m\\033[H%-80s' \"frame $n\"; n=$((n+1)); sleep 0.05; done"],
                workingDirectory: root.path)
        }
        let desktop = TerminalWallpaperConfig(command: program("desktop-starts", color: 41), render: render,
            behavior: .init(allDisplays: false, pauseOnFullscreen: false)).normalized()
        try store.saveConfig(desktop)
        let agent = TerminalWallpaperAgentDelegate(configurationURL: store.configURL, managesLockScreenPresentation: false,
            screensProvider: { screens }, desktopWindowPresenter: { _ in })
        defer {
            agent.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification))
            try? FileManager.default.removeItem(at: root)
        }
        agent.applicationDidFinishLaunching(.init(name: NSApplication.didFinishLaunchingNotification))
        agent.lockScreenStateChanged(true)
        func until(line: Int = #line, _ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(terminalTestWaitLimit)
            while !condition() {
                let expired = Date() >= deadline
                try #require(!expired, "Waiting at line \(line), Lock Screen colors: \(String(describing: lockFrameColors()))")
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        func lockFrameColors() -> (red: Int, blue: Int)? {
            guard let source = CGImageSourceCreateWithURL(store.lockScreenFrameURL as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return dominantColors(image)
        }
        func send(_ config: TerminalWallpaperConfig) throws {
            try store.saveConfig(config)
            try store.saveCommand(.init(action: .update, config: config))
        }
        try await until { (lockFrameColors()?.red ?? 0) > 0 }
        let desktopChild = try #require(store.loadHealth()?.childPID)

        var withProgram = desktop
        withProgram.lockScreenProgram = TerminalLockScreenProgram(
            TerminalWallpaperConfig(command: program("lock-starts", color: 44), render: render))
        try send(withProgram.normalized())
        try await until { (lockFrameColors()?.blue ?? 0) > 0 && lockFrameColors()?.red == 0 }

        // Launch at Login is a future-startup preference only.
        var login = withProgram.normalized()
        login.behavior.launchAtLogin = true
        try send(login)
        for _ in 0..<80 { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        #expect(try String(contentsOf: root.appendingPathComponent("lock-starts"), encoding: .utf8) == "x")

        try send(desktop)
        try await until { (lockFrameColors()?.red ?? 0) > 0 && lockFrameColors()?.blue == 0 }
        #expect(store.loadHealth()?.childPID == desktopChild)
        #expect(try String(contentsOf: root.appendingPathComponent("desktop-starts"), encoding: .utf8) == "x")
    }
}

/// Counts pixels whose red or blue channel clearly dominates.
private func dominantColors(_ image: CGImage) -> (red: Int, blue: Int) {
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { return (0, 0) }
    var red = 0, blue = 0
    for index in stride(from: 0, to: pixels.count, by: 4) {
        let r = Int(pixels[index]), b = Int(pixels[index + 2]), g = Int(pixels[index + 1])
        if r > 120, r > g + 60, r > b + 60 { red += 1 }
        if b > 120, b > r + 60, b > g + 40 { blue += 1 }
    }
    return (red, blue)
}
