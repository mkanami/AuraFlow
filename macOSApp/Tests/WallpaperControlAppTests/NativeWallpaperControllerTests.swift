import Darwin
import AVFoundation
import Foundation
import os
import Testing
@testable import AuraWallpaperCore
@testable import WallpaperControlApp
import AuraTerminalWallpaperCore

private struct NativeRuntimeFixture {
    let root: URL
    let store: WallpaperRuntimeStore
    let helperURL: URL
    let videoURL: URL

    init(
        _ name: String,
        pidPersistenceFailureProvider: ((Int32) -> Error?)? = nil
    ) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AuraFlowNativeRuntimeTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = WallpaperRuntimeStore(
            appSupportURL: root.appendingPathComponent("Support", isDirectory: true),
            launchAgentURL: root.appendingPathComponent("LaunchAgents/com.andrijvergeles.auraflow.plist"),
            launchctlRunner: { _ in
                LaunchctlResult(succeeded: true)
            },
            pidPersistenceFailureProvider: pidPersistenceFailureProvider
        )
        try store.ensureDirectories()

        helperURL = root.appendingPathComponent("mock-agent.sh")
        let script = """
        #!/bin/bash
        trap 'exit 0' TERM INT
        while :; do
            /bin/sleep 1 &
            child=$!
            wait "$child"
        done
        """
        try script.write(to: helperURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helperURL.path)

        videoURL = root.appendingPathComponent("wallpaper.png")
        let png = Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwC"
                + "AAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        )!
        FileManager.default.createFile(
            atPath: videoURL.path,
            contents: png,
            attributes: nil
        )
    }

    func cleanup() {
        let pid = store.loadPID()
        try? store.disableLaunchAgent()
        // Let the persisted process identity decide whether the PID belongs
        // to this fixture. The script may have exec'd its interpreter, so
        // comparing against the script path makes cleanup report a false
        // identity mismatch and leaks the helper into later tests.
        _ = store.terminateDaemon(timeout: 0.2)
        if let pid {
            reapTestChild(pid)
        }
        try? FileManager.default.removeItem(at: root)
    }
}

@Test(arguments: [false, true], [false, true])
func wallpaperAudioVolumePreservesLoginAndLockPreferences(login: Bool, lock: Bool) async throws {
    let fixture = try NativeRuntimeFixture("audio-preferences")
    defer { fixture.cleanup() }
    var expected = fixture.store.loadConfig()
    expected.autostart = login
    expected.show_on_lock_screen = lock
    expected.volume = 0.42
    var original = expected; original.volume = 0
    try fixture.store.saveConfig(original)
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL, lockScreenSaverInstaller: installer)
    let status = try await controller.setVolume(0.42)
    #expect(status.config == expected)
    #expect(installer.desktopAgentInstallCallCount == 0)
    #expect(installer.installedLockScreenOnlyVideoURL == nil)
    #expect(installer.uninstallCallCount == 0)
    #expect(installer.playbackSpeedUpdates.isEmpty)
    #expect(installer.scaleModeUpdates.isEmpty)
}

@Test func wallpaperAudioUpdatesRunningAgentWithoutReloadingVideo() async throws {
    let fixture = try NativeRuntimeFixture("audio-running")
    defer { fixture.cleanup() }
    var config = fixture.store.loadConfig()
    config.show_on_lock_screen = false
    try fixture.store.saveConfig(config)
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL, lockScreenSaverInstaller: installer)
    _ = try await controller.start(videoURL: fixture.videoURL, speed: 1.25)
    let pid = fixture.store.loadPID()
    let before = fixture.store.loadConfig()
    let installsBeforeVolume = installer.desktopAgentInstallCallCount
    _ = try await controller.setVolume(0.35)
    var expected = before; expected.volume = 0.35
    #expect(fixture.store.loadConfig() == expected)
    #expect(fixture.store.loadPID() == pid)
    #expect(fixture.store.loadCommand()?.action == .updateVolume)
    #expect(installer.desktopAgentInstallCallCount == installsBeforeVolume)
}

private enum TestInstallerError: Error {
    case installFailed
    case uninstallFailed
    case scaleModeUpdateFailed
}

@Test func sharedReadinessRejectsEarlierCommandsAndLegacyEmptyMarkers() throws {
    let fixture = try NativeRuntimeFixture("shared-readiness-command")
    defer { fixture.cleanup() }
    fixture.store.markLockScreenAgentReady(true)
    #expect(fixture.store.isLockScreenAgentReady())
    #expect(!fixture.store.isLockScreenAgentReady(operationID: 42))
    fixture.store.markLockScreenAgentReady(true, operationID: 41)
    #expect(!fixture.store.isLockScreenAgentReady(operationID: 42))
    fixture.store.markLockScreenAgentReady(true, operationID: 42)
    #expect(fixture.store.isLockScreenAgentReady(operationID: 42))
    fixture.store.markLockScreenAgentReady(false)
    #expect(!fixture.store.isLockScreenAgentReady())
}

@Test func sharedStartRebindsTheNativeBridgeAfterInstallationCommits() async throws {
    let fixture = try NativeRuntimeFixture("shared-start-source-commit")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    var desktopWasLaunchedBeforeInstall = false
    installer.onInstallForDesktopAgent = {
        desktopWasLaunchedBeforeInstall = fixture.store.loadCommand()?.action == .reload
        fixture.store.markLockScreenAgentReady(true, operationID: 1)
    }
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer)
    _ = try await controller.start(videoURL: fixture.videoURL, speed: 1)
    #expect(desktopWasLaunchedBeforeInstall)
    let command = try #require(fixture.store.loadCommand())
    #expect(command.action == .rearmLockScreen && command.config?.video_path == fixture.videoURL.path)
    #expect(!fixture.store.isLockScreenAgentReady(), "The pre-install assertion must not advertise the committed source as ready")
}

private final class RuntimeModernInstaller: ModernLockScreenInstalling {
    let isAvailable = true
    var isInstalled: Bool

    init(isInstalled: Bool) {
        self.isInstalled = isInstalled
    }

    func install(videoURL: URL) throws {
        isInstalled = true
    }

    func installLockScreenOnly(videoURL: URL) throws {
        isInstalled = true
    }

    func uninstall() throws {
        isInstalled = false
    }

    func lockScreenOnlyStatus(
        videoURL: URL?
    ) -> LockScreenOnlyGenerationStatus {
        LockScreenOnlyGenerationStatus(
            installed: isInstalled,
            sourceMatches: isInstalled,
            assetValid: isInstalled,
            providerAvailable: isInstalled,
            providerRunning: isInstalled,
            wallpaperStoreValid: isInstalled,
            screenSaverSelected: isInstalled
        )
    }

    func repairLockScreenOnlyGeneration(
        videoURL: URL,
        shouldProceed: @escaping () -> Bool
    ) throws -> Bool {
        false
    }
}

private enum NativeTestAgentError: Error {
    case readinessHandshakeFailed
}

private final class PIDPersistenceFailureGate {
    var error: Error?
    var failedPID: Int?
}

private final class BlockingDesktopInstallGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var entered = false
    private var released = false

    func blockUntilReleased() {
        condition.lock()
        entered = true
        condition.broadcast()
        while !released {
            condition.wait()
        }
        condition.unlock()
    }

    func waitUntilEntered(timeout: TimeInterval) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while !entered {
            guard condition.wait(until: deadline) else {
                return entered
            }
        }
        return true
    }

    func release() {
        condition.lock()
        released = true
        condition.broadcast()
        condition.unlock()
    }
}

private func terminateAndReapTestAgent(_ agent: Process) {
    let pid = agent.processIdentifier
    var status: Int32 = 0
    // The controller can already have reaped this fixture via waitpid.
    // Foundation's cached isRunning/waitUntilExit state then never completes.
    let result = waitpid(pid, &status, WNOHANG)
    if result == pid || (result == -1 && errno == ECHILD) { return }
    if result == 0 {
        kill(pid, SIGKILL)
        reapTestChild(Int(pid))
    }
}

private func reapTestChild(_ pid: Int) {
    var status: Int32 = 0
    for _ in 0..<20 {
        let result = waitpid(pid_t(pid), &status, WNOHANG)
        if result == pid_t(pid) || result == -1 {
            return
        }
        usleep(50_000)
    }
}

private func writeTestVideo(to url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 16,
            AVVideoHeightKey: 16,
        ]
    )
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
            kCVPixelBufferWidthKey as String: 16,
            kCVPixelBufferHeightKey as String: 16,
        ]
    )
    #expect(writer.canAdd(input))
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)

    while !input.isReadyForMoreMediaData {
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault,
        16,
        16,
        kCVPixelFormatType_32ARGB,
        nil,
        &pixelBuffer
    )
    #expect(status == kCVReturnSuccess)
    let frame = try #require(pixelBuffer)
    CVPixelBufferLockBaseAddress(frame, [])
    if let baseAddress = CVPixelBufferGetBaseAddress(frame) {
        baseAddress.initializeMemory(as: UInt8.self, repeating: 0xFF, count: 16 * 16 * 4)
    }
    CVPixelBufferUnlockBaseAddress(frame, [])
    #expect(adaptor.append(frame, withPresentationTime: .zero))
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
}

private func launchReadyTestAgent(
    executableURL: URL = URL(fileURLWithPath: "/usr/bin/tail")
) throws -> Process {
    let agent = Process()
    if executableURL == URL(fileURLWithPath: "/usr/bin/tail") {
        agent.executableURL = URL(fileURLWithPath: "/bin/bash")
        agent.arguments = ["-c", "exec /usr/bin/tail -f /dev/null"]
    } else {
        agent.executableURL = executableURL
        agent.arguments = ["-f", "/dev/null"]
    }
    agent.standardOutput = FileHandle.nullDevice
    agent.standardError = FileHandle.nullDevice
    try agent.run()

    var executablePath = [Int8](repeating: 0, count: 4_096)
    for _ in 0..<50 {
        let pathLength = proc_pidpath(
            agent.processIdentifier,
            &executablePath,
            UInt32(executablePath.count)
        )
        if pathLength > 0,
           URL(fileURLWithPath: stringFromNullTerminated(executablePath))
                .resolvingSymlinksInPath().path
                == executableURL.resolvingSymlinksInPath().path {
            return agent
        }
        usleep(20_000)
    }
    terminateAndReapTestAgent(agent)
    throw NativeTestAgentError.readinessHandshakeFailed
}

private final class RecordingLockScreenSaverInstaller: LockScreenSaverInstalling {
    var requiresNativeBridge = false
    var supportsSecureLockScreen = true
    var requiresSessionPromotion = false

    var capabilities: PlatformCapabilities {
        // Keep the recording adapter independent from the private framework.
        // The dedicated fail-closed test opts into the production capability
        // explicitly, without requiring every controller fixture to launch a
        // real macOS 26 bridge process.
        PlatformCapabilities(
            platformName: "macOS 26 test provider",
            minimumMajorOSVersion: 26,
            supportsLockScreen: true,
            supportsLockScreenOnly: true,
            supportsSecureLockScreen: supportsSecureLockScreen,
            supportsAnimatedMedia: true,
            usesPrivateWallpaperFramework: requiresNativeBridge,
            availabilityMessage: "Test Lock Screen provider"
        )
    }
    private(set) var installedVideoURL: URL?
    private(set) var desktopAgentInstallCallCount = 0
    private(set) var installedLockScreenOnlyVideoURL: URL?
    private(set) var sourceAtInstall: URL?
    var sourceProviderAtInstall: (() -> URL?)?
    var onInstallForDesktopAgent: (() -> Void)?
    var onInstallLockScreenOnly: (() -> Void)?
    private(set) var uninstallCallCount = 0
    private(set) var preservingUninstallCallCount = 0
    private(set) var playbackSpeedUpdates: [(URL, Double)] = []
    private(set) var scaleModeUpdates: [(URL, WallpaperScaleMode)] = []
    var installError: TestInstallerError?
    var failNextDesktopInstall = false
    var uninstallError: TestInstallerError?
    var scaleModeUpdateError: TestInstallerError?
    var lockScreenOnlyStatusOverride: LockScreenOnlyGenerationStatus?
    var runtimeAliveProbe: (() -> Bool)?
    var onUninstall: (() -> Void)?
    private(set) var playbackPauseCount = 0
    private(set) var runtimeAliveDuringUninstall: Bool?

    private(set) var isInstalled = false

    func install(videoURL: URL) throws {
        sourceAtInstall = sourceProviderAtInstall?()
        if failNextDesktopInstall {
            failNextDesktopInstall = false
            throw TestInstallerError.installFailed
        }
        if let installError {
            throw installError
        }
        installedVideoURL = videoURL
        isInstalled = true
    }

    func installForDesktopAgent(videoURL: URL) throws {
        desktopAgentInstallCallCount += 1
        onInstallForDesktopAgent?()
        try install(videoURL: videoURL)
    }

    func installLockScreenOnly(videoURL: URL) throws {
        sourceAtInstall = sourceProviderAtInstall?()
        onInstallLockScreenOnly?()
        if let installError {
            throw installError
        }
        installedLockScreenOnlyVideoURL = videoURL
        isInstalled = true
    }

    func uninstall() throws {
        runtimeAliveDuringUninstall = runtimeAliveProbe?()
        if let uninstallError {
            throw uninstallError
        }
        isInstalled = false
        uninstallCallCount += 1
    }

    func uninstallLockScreenOnlyPreservingCurrentDesktop() throws {
        onUninstall?()
        runtimeAliveDuringUninstall = runtimeAliveProbe?()
        if let uninstallError {
            throw uninstallError
        }
        preservingUninstallCallCount += 1
        isInstalled = false
        uninstallCallCount += 1
    }

    func pauseLockScreenOnlyPlayback(videoURL: URL) async throws -> Bool {
        playbackPauseCount += 1
        return true
    }

    var requiresLockScreenSessionPromotion: Bool {
        requiresSessionPromotion
    }

    func updatePlaybackSpeed(
        videoURL: URL,
        speed: Double
    ) async throws -> Bool {
        playbackSpeedUpdates.append((videoURL, speed))
        return true
    }

    func updateScaleMode(
        videoURL: URL,
        mode: WallpaperScaleMode
    ) async throws -> Bool {
        scaleModeUpdates.append((videoURL, mode))
        if let scaleModeUpdateError {
            throw scaleModeUpdateError
        }
        return true
    }

    func lockScreenOnlyStatus(
        videoURL: URL?
    ) -> LockScreenOnlyGenerationStatus {
        if let lockScreenOnlyStatusOverride {
            return lockScreenOnlyStatusOverride
        }
        let installed = isInstalled
        let sourceMatches = installedLockScreenOnlyVideoURL
            .map { $0.standardizedFileURL == videoURL?.standardizedFileURL }
            ?? false
        return LockScreenOnlyGenerationStatus(
            installed: installed,
            sourceMatches: sourceMatches,
            assetValid: installed,
            providerAvailable: installed,
            providerRunning: installed,
            wallpaperStoreValid: installed,
            screenSaverSelected: installed
        )
    }
}

@Test func nativeStatusWithoutHelperReportsUnavailable() async throws {
    let fixture = try NativeRuntimeFixture("status")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    let status = try controller.status()

    #expect(status.running == false)
    #expect(status.pid == nil)
    #expect(status.health?.available == false)
}

@Test func nativeLockScreenCapabilitiesFailClosedWithoutBridge() async throws {
    let fixture = try NativeRuntimeFixture("missing-native-bridge")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    installer.requiresNativeBridge = true
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer,
        nativeBridgeURL: fixture.root.appendingPathComponent(
            "missing-native-bridge"
        )
    )

    #expect(controller.lockScreenCapabilities.supportsLockScreen == false)
    #expect(controller.lockScreenCapabilities.supportsSecureLockScreen == false)
    await expectAsyncThrowing(NativeWallpaperControllerError.self) {
        try await controller.prepareLockScreenMedia(videoURL: fixture.videoURL)
    }
}

@Test func runtimeNativeBridgeFailureUsesLegacyFallback() async throws {
    let fixture = try NativeRuntimeFixture("native-bridge-runtime-failure")
    defer { fixture.cleanup() }

    try fixture.store.saveConfig(
        ControlConfig(
            video_path: fixture.videoURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)

    let modernInstaller = RuntimeModernInstaller(isInstalled: true)
    let modern = ModernMacOS26Adapter(
        installer: modernInstaller,
        operatingSystemVersion: OperatingSystemVersion(
            majorVersion: 27,
            minorVersion: 0,
            patchVersion: 0
        )
    )
    let legacyInstaller = RecordingLockScreenSaverInstaller()
    let adapter = WallpaperPlatformAdapter(
        modern: modern,
        legacy: LegacyMacOSAdapter(installer: legacyInstaller)
    )
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: adapter,
        nativeBridgeURL: fixture.root.appendingPathComponent("bridge")
    )

    controller.markNativeLockScreenBridgeUnavailable(
        reason: "private provider ABI changed"
    )

    #expect(controller.lockScreenCapabilities.usesPrivateWallpaperFramework == false)
    #expect(
        controller.lockScreenCapabilities.availabilityMessage?
            .contains("became unavailable") == true
    )
    try await controller.syncLockScreenSaver()

    #expect(legacyInstaller.installedVideoURL == fixture.videoURL)
    #expect(modernInstaller.isInstalled == false)
    #expect(fixture.store.loadLockScreenOnlySource() == fixture.videoURL.standardizedFileURL)
    #expect(fixture.store.status().lock_screen_only == true)
    #expect(fixture.store.loadConfig().video_path == fixture.videoURL.path)
}

@Test(arguments: ["Lock Screen is disabled.",
                  "Lock Screen presentation was cancelled by unlock.",
                  "Native Lock Screen bridge is shutting down."])
func runtimeNativeBridgeCancellationKeepsSecureRoute(reason: String) throws {
    let fixture = try NativeRuntimeFixture("native-cancellation")
    defer { fixture.cleanup() }
    let adapter = WallpaperPlatformAdapter(
        modern: ModernMacOS26Adapter(
            installer: RuntimeModernInstaller(isInstalled: true),
            operatingSystemVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        ),
        legacy: LegacyMacOSAdapter(installer: RecordingLockScreenSaverInstaller())
    )
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: adapter,
        nativeBridgeURL: fixture.root.appendingPathComponent("bridge")
    )
    controller.markNativeLockScreenBridgeUnavailable(reason: "native-lock-bridge-unavailable: " + reason)
    #expect(controller.lockScreenCapabilities.usesPrivateWallpaperFramework)
    #expect(adapter.isInstalled)
}

@Test func terminateDaemonDoesNotSignalProcessWithMismatchedIdentity() async throws {
    let fixture = try NativeRuntimeFixture("pid-identity")
    defer { fixture.cleanup() }

    let agent = Process()
    agent.executableURL = fixture.helperURL
    try agent.run()
    defer { terminateAndReapTestAgent(agent) }

    try fixture.store.savePID(agent.processIdentifier)
    #expect(
        FileManager.default.fileExists(
            atPath: fixture.store.daemonIdentityURL.path
        )
    )

    let mismatchedIdentity = """
    {"executablePath":"/definitely/not/auraflow","startTimeMicros":1}
    """
    try Data(mismatchedIdentity.utf8).write(
        to: fixture.store.daemonIdentityURL,
        options: .atomic
    )

    let pid = Int(agent.processIdentifier)
    #expect(
        fixture.store.terminateDaemon(timeout: 0.2)
            == .identityMismatch
    )
    #expect(fixture.store.loadPID() == nil)
    #expect(
        FileManager.default.fileExists(
            atPath: fixture.store.daemonIdentityURL.path
        ) == false
    )
    #expect(fixture.store.processIsAlive(pid: pid))
}

@Test func runtimeOwnershipRequiresMatchingProcessIdentity() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlowRuntimeOwnership-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support"),
        launchAgentURL: root.appendingPathComponent("LaunchAgents/agent.plist"),
        launchctlRunner: { _ in LaunchctlResult(succeeded: true) }
    )
    try store.ensureDirectories()
    try store.savePID()
    #expect(store.ownsRuntimeProcess())

    try Data("{\"executablePath\":\"/definitely/not/auraflow\",\"startTimeMicros\":1}".utf8)
        .write(to: store.daemonIdentityURL, options: .atomic)
    #expect(store.ownsRuntimeProcess() == false)
    store.removePID()
}

@Test func terminateDaemonStopsLegacyProcessByExpectedExecutablePath() async throws {
    let fixture = try NativeRuntimeFixture("legacy-pid-identity")
    defer { fixture.cleanup() }

    let shellURL = URL(fileURLWithPath: "/usr/bin/tail")
    let agent = try launchReadyTestAgent()
    defer {
        if agent.isRunning {
            kill(agent.processIdentifier, SIGKILL)
            agent.waitUntilExit()
        }
    }

    // launchReadyTestAgent() waits for the process to exec tail before
    // returning, so the identity fallback check does not depend on timing.
    var executablePath = [Int8](repeating: 0, count: 4_096)
    var pathLength: Int32 = 0
    for _ in 0..<50 {
        pathLength = proc_pidpath(
            agent.processIdentifier,
            &executablePath,
            UInt32(executablePath.count)
        )
        if pathLength > 0,
           stringFromNullTerminated(executablePath) == shellURL.path {
            break
        }
        usleep(20_000)
    }
    #expect(pathLength > 0)
    #expect(stringFromNullTerminated(executablePath) == shellURL.path)
    try fixture.store.savePID(agent.processIdentifier)
    try FileManager.default.removeItem(at: fixture.store.daemonIdentityURL)

    let pid = Int(agent.processIdentifier)
    let termination = fixture.store.terminateDaemon(
        timeout: 0.2,
        expectedExecutableURL: shellURL
    )
    // tail can exit between the verified identity check and the first
    // post-SIGTERM poll. Both outcomes prove that the expected process was
    // safely handled; the test must not depend on that tiny scheduling race.
    #expect(termination.succeeded)
    #expect(fixture.store.loadPID() == nil)
    #expect(fixture.store.processIsAlive(pid: pid) == false)
}

@Test func processManagerRecognizesLegacyExpectedExecutableWhenIdentityIsMissing() async throws {
    let fixture = try NativeRuntimeFixture("legacy-extra-expected-path")
    defer { fixture.cleanup() }

    let agent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)
    try FileManager.default.removeItem(at: fixture.store.daemonIdentityURL)

    let manager = DaemonProcessManager(
        store: fixture.store,
        expectedExecutableURL: fixture.root.appendingPathComponent("new/AuraWallpaperAgent"),
        additionalExpectedExecutableURLs: [URL(fileURLWithPath: "/usr/bin/tail")]
    )
    #expect(manager.processStatus == .owned)
    #expect(manager.terminate(timeout: 0.2).succeeded)
    #expect(fixture.store.loadPID() == nil)
}

@Test func launchAgentHelperPathCanBeRecoveredBeforeMigration() throws {
    let fixture = try NativeRuntimeFixture("legacy-launch-agent-path")
    defer { fixture.cleanup() }

    let legacyHelperURL = fixture.root.appendingPathComponent("AuraWallpaperAgent")
    try fixture.store.enableLaunchAgent(helperPath: legacyHelperURL.path)

    #expect(fixture.store.loadLaunchAgentExecutableURL() == legacyHelperURL)
}

@Test func lockScreenOnlyWithAnotherVideoKeepsTheDesktopAgentPlaying() async throws {
    let fixture = try NativeRuntimeFixture("lock-beside-desktop")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    let lockVideo = fixture.root.appendingPathComponent("lock-only.mp4")
    try FileManager.default.copyItem(at: fixture.videoURL, to: lockVideo)

    let started = try await controller.start(videoURL: fixture.videoURL, speed: nil)
    let desktopPID = try #require(started.pid)

    let status = try await controller.installLockScreenVideo(lockVideo, placement: .besideDesktop)

    // The Desktop keeps playing its video in the same agent.
    #expect(status.running && status.lock_screen_only == false)
    #expect(status.pid == desktopPID && fixture.store.processIsAlive(pid: desktopPID))
    #expect(!fixture.store.isLockScreenOnlyAgent() && fixture.store.loadLockScreenOnlySource() == nil)
    #expect(fixture.store.loadConfig().video_path == fixture.videoURL.path)
    // The Lock Screen gets its own video through the shared route: no
    // promotion is needed when the Mac locks.
    #expect(status.lock_screen_source == lockVideo.standardizedFileURL.path)
    #expect(fixture.store.effectiveLockScreenSourceURL(for: fixture.store.loadConfig()) == lockVideo.standardizedFileURL)
    #expect(installer.installedVideoURL == lockVideo.standardizedFileURL)
    #expect(installer.installedLockScreenOnlyVideoURL == nil)
    #expect(fixture.store.loadCommand()?.action == .rearmLockScreen)

    // Pausing pauses both places; the Lock Screen keeps its own video.
    _ = try controller.stop()
    #expect(fixture.store.isPaused())
    #expect(fixture.store.effectiveLockScreenSourceURL(for: fixture.store.loadConfig()) == lockVideo.standardizedFileURL)
    _ = try controller.resume()

    // Start plays one wallpaper on both places again.
    let restarted = try await controller.start(videoURL: fixture.videoURL, speed: nil)
    #expect(restarted.lock_screen_source == nil && fixture.store.loadDesktopLockScreenSource() == nil)
    #expect(installer.installedVideoURL == fixture.videoURL)
}

@Test func lockScreenOnlyWithTheDesktopVideoMovesItAndClearsASeparateLockVideo() async throws {
    let fixture = try NativeRuntimeFixture("lock-move-desktop")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    let lockVideo = fixture.root.appendingPathComponent("lock-only.mp4")
    try FileManager.default.copyItem(at: fixture.videoURL, to: lockVideo)
    _ = try await controller.start(videoURL: fixture.videoURL, speed: nil)
    _ = try await controller.installLockScreenVideo(lockVideo, placement: .besideDesktop)
    #expect(fixture.store.loadDesktopLockScreenSource() != nil)

    // The Desktop's own video goes to the Lock Screen only, as before.
    let status = try await controller.installLockScreenVideo(fixture.videoURL, placement: .alone)
    #expect(status.lock_screen_only == true && !status.running)
    #expect(fixture.store.isLockScreenOnlyAgent())
    #expect(fixture.store.loadDesktopLockScreenSource() == nil)
    // The status names what the Lock Screen plays.
    #expect(status.lock_screen_source == fixture.videoURL.standardizedFileURL.path)
}

@Test func nativeStartWritesConfigAndLaunchesMockHelper() async throws {
    let fixture = try NativeRuntimeFixture("start")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    let status = try await controller.start(videoURL: fixture.videoURL, speed: 1.75)
    let config = fixture.store.loadConfig()
    let command = fixture.store.loadCommand()

    #expect(config.video_path == fixture.videoURL.path)
    #expect(config.playback_speed == 1.75)
    #expect(config.show_on_lock_screen == true)
    #expect(status.pid != nil)
    #expect(fixture.store.processIsAlive(pid: status.pid))
    #expect(command?.action == .rearmLockScreen)
    #expect(command?.operationID == 2)
    #expect(command?.config?.video_path == fixture.videoURL.path)
    #expect(installer.installedVideoURL == fixture.videoURL)
    #expect(installer.installedLockScreenOnlyVideoURL == nil)
}

@Test func nativeStartPreservesExplicitLockScreenPreference() async throws {
    let fixture = try NativeRuntimeFixture("start-preserves-lock-preference")
    defer { fixture.cleanup() }

    try fixture.store.saveConfig(
        ControlConfig(
            video_path: "",
            playback_speed: 1.0,
            show_on_lock_screen: false
        )
    )
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    _ = try await controller.start(videoURL: fixture.videoURL, speed: nil)

    #expect(fixture.store.loadConfig().show_on_lock_screen == false)
}

@Test func nativeStartLaunchesDesktopBeforeLockScreenPreparationCompletes() async throws {
    let fixture = try NativeRuntimeFixture("start-before-lock-screen-preparation")
    defer { fixture.cleanup() }

    let installGate = BlockingDesktopInstallGate()
    let installer = RecordingLockScreenSaverInstaller()
    installer.onInstallForDesktopAgent = {
        installGate.blockUntilReleased()
    }
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    let videoURL = fixture.videoURL
    let startTask = Task.detached {
        try await controller.start(videoURL: videoURL, speed: 1.0)
    }
    defer { installGate.release() }

    #expect(installGate.waitUntilEntered(timeout: 10.0))
    let desktopPID = fixture.store.loadPID()
    #expect(desktopPID != nil)
    #expect(fixture.store.processIsAlive(pid: desktopPID))
    #expect(fixture.store.loadCommand()?.action == .reload)

    installGate.release()
    let status = try await startTask.value
    #expect(status.running)
}

@Test func nativeStartCoversTheDesktopBeforeRestartingTheSystemWallpaperService() async throws {
    // Installing the Lock Screen route restarts Apple's WallpaperAgent, which
    // leaves a grey desktop. AuraFlow's own window has to be up before that.
    let fixture = try NativeRuntimeFixture("start-covers-desktop")
    defer { fixture.cleanup() }
    let store = fixture.store
    let installer = RecordingLockScreenSaverInstaller()
    let coveredAtInstall = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    installer.onInstallForDesktopAgent = {
        let covered = NativeWallpaperController.desktopSurfaceIsPresented(store.loadHealth())
        coveredAtInstall.withLock { $0.append(covered) }
    }
    let controller = try NativeWallpaperController(store: store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer, desktopSurfaceTimeout: 60)
    let videoURL = fixture.videoURL
    let start = Task.detached { try await controller.start(videoURL: videoURL, speed: 1) }
    let deadline = Date().addingTimeInterval(30)
    while !store.processIsAlive(pid: store.loadPID()), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    // The agent first reports that its window exists, then that it is visible.
    try store.saveHealth(DaemonHealth(windows: 1, visible_desktop_windows: 0))
    try await Task.sleep(for: .milliseconds(400))
    #expect(coveredAtInstall.withLock { $0 }.isEmpty, "An invisible window must not count as covering the desktop")
    try store.saveHealth(DaemonHealth(windows: 1, visible_desktop_windows: 1))
    #expect(try await start.value.running)
    #expect(coveredAtInstall.withLock { $0 } == [true])
}

@Test func missingDesktopSurfaceOnlyDelaysStart() async throws {
    let fixture = try NativeRuntimeFixture("start-without-surface")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer, desktopSurfaceTimeout: 0.2)
    #expect(try await controller.start(videoURL: fixture.videoURL, speed: 1).running)
    #expect(installer.desktopAgentInstallCallCount == 1)
}

@Test func desktopSurfaceNeedsEveryDisplayCovered() {
    #expect(!NativeWallpaperController.desktopSurfaceIsPresented(nil))
    #expect(!NativeWallpaperController.desktopSurfaceIsPresented(DaemonHealth(windows: 0, visible_desktop_windows: 0)))
    #expect(!NativeWallpaperController.desktopSurfaceIsPresented(DaemonHealth(windows: 2, visible_desktop_windows: 1)))
    #expect(NativeWallpaperController.desktopSurfaceIsPresented(DaemonHealth(windows: 2, visible_desktop_windows: 2)))
}

@Test func runtimeCommandDecodesLegacyPayloadWithoutOperationID() async throws {
    let data = Data(
        """
        {"id":"legacy","action":"pause","created_at":1}
        """.utf8
    )
    let command = try JSONDecoder().decode(
        WallpaperRuntimeCommand.self,
        from: data
    )
    #expect(command.operationID == nil)
    #expect(command.action == .pause)
}

@Test func nativeLockScreenOnlyDoesNotChangeDesktopOrLaunchAgent() async throws {
    let fixture = try NativeRuntimeFixture("lock-screen-only")
    defer { fixture.cleanup() }

    let desktopURL = fixture.root.appendingPathComponent("desktop.mp4")
    FileManager.default.createFile(
        atPath: desktopURL.path,
        contents: Data([1, 2, 3, 4]),
        attributes: nil
    )
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: desktopURL.path,
            playback_speed: 1.0
        )
    )

    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    let status = try await controller.installLockScreenVideo(fixture.videoURL, placement: .alone)
    let config = fixture.store.loadConfig()

    #expect(status.running == false)
    #expect(status.pid == nil)
    #expect(config.video_path == desktopURL.path)
    #expect(config.show_on_lock_screen == true)
    #expect(installer.installedVideoURL == nil)
    #expect(installer.installedLockScreenOnlyVideoURL == fixture.videoURL)
    #expect(fixture.store.loadLockScreenOnlySource() == fixture.videoURL.standardizedFileURL)
    #expect(FileManager.default.fileExists(atPath: fixture.store.lastFrameURL.path))
}

@Test func failedLockScreenOnlyInstallPreservesPreviousSource() async throws {
    let fixture = try NativeRuntimeFixture("lock-screen-only-install-failure")
    defer { fixture.cleanup() }

    let previousSource = fixture.root.appendingPathComponent("previous.mp4")
    try fixture.store.saveLockScreenOnlySource(previousSource)

    let installer = RecordingLockScreenSaverInstaller()
    installer.installError = .installFailed
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    await expectAsyncThrowing(TestInstallerError.self) {
        _ = try await controller.installLockScreenVideo(fixture.videoURL, placement: .alone)
    }
    #expect(
        fixture.store.loadLockScreenOnlySource()
            == previousSource.standardizedFileURL
    )
    #expect(installer.installedLockScreenOnlyVideoURL == nil)
}

@Test func failedLockScreenUninstallPreservesSource() async throws {
    let fixture = try NativeRuntimeFixture("lock-screen-uninstall-failure")
    defer { fixture.cleanup() }

    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    let installer = RecordingLockScreenSaverInstaller()
    try await installer.installLockScreenOnly(videoURL: fixture.videoURL)
    installer.uninstallError = .uninstallFailed
    let original = fixture.store.loadConfig()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    await expectAsyncThrowing(TestInstallerError.self) {
        _ = try await controller.setShowOnLockScreen(false)
    }
    #expect(
        fixture.store.loadLockScreenOnlySource()
            == fixture.videoURL.standardizedFileURL
    )
    #expect(installer.isInstalled)
    #expect(fixture.store.loadConfig() == original)
}

@Test func failedClearRestartsPreviousLockScreenAgent() async throws {
    let fixture = try NativeRuntimeFixture("clear-lock-screen-rollback")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    try await installer.installLockScreenOnly(videoURL: fixture.videoURL)
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: "",
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    fixture.store.markLockScreenOnlyAgent(true)
    let previousAgent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(previousAgent) }
    try fixture.store.savePID(previousAgent.processIdentifier)
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    let previousPID = Int(previousAgent.processIdentifier)
    #expect(fixture.store.processIsAlive(pid: previousPID))
    installer.uninstallError = .uninstallFailed

    await expectAsyncThrowing(TestInstallerError.self) {
        _ = try await controller.clearWallpaper()
    }

    let restoredPID = try #require(fixture.store.loadPID())
    #expect(restoredPID != previousPID)
    #expect(fixture.store.processIsAlive(pid: restoredPID))
    #expect(fixture.store.isLockScreenOnlyAgent())
    #expect(
        fixture.store.loadLockScreenOnlySource()
            == fixture.videoURL.standardizedFileURL
    )
    #expect(fixture.store.loadConfig().show_on_lock_screen == true)
    #expect(fixture.store.loadCommand()?.action == .reload)
}

@Test func legacyScreenSaverAppliesLockScreenOnlyWithoutAgent() async throws {
    let fixture = try NativeRuntimeFixture("legacy-lock-screen-only")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    installer.sourceProviderAtInstall = {
        fixture.store.loadLockScreenOnlySource()
    }
    let legacyPlatform = LegacyMacOSAdapter(
        installer: installer,
        isAvailable: true
    )
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: legacyPlatform
    )

    #expect(legacyPlatform.capabilities.supportsLockScreenOnly)
    let status = try await controller.installLockScreenVideo(fixture.videoURL, placement: .alone)

    #expect(status.running == false)
    #expect(status.lock_screen_only == true)
    #expect(fixture.store.loadPID() == nil)
    #expect(fixture.store.loadLockScreenOnlySource() == fixture.videoURL.standardizedFileURL)
    #expect(installer.installedVideoURL == fixture.videoURL)
    #expect(installer.installedLockScreenOnlyVideoURL == nil)
    #expect(installer.sourceAtInstall == fixture.videoURL.standardizedFileURL)
}

@Test func legacySyncKeepsTheLockOnlySourceOffTheDesktop() async throws {
    let fixture = try NativeRuntimeFixture("legacy-sync-lock-only-migration")
    defer { fixture.cleanup() }

    let desktopURL = fixture.root.appendingPathComponent("desktop.mp4")
    try Data([1, 2, 3]).write(to: desktopURL)
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: desktopURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)

    let installer = RecordingLockScreenSaverInstaller()
    let legacyPlatform = LegacyMacOSAdapter(
        installer: installer,
        isAvailable: true
    )
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: legacyPlatform
    )

    try await controller.syncLockScreenSaver()

    #expect(installer.installedVideoURL == fixture.videoURL)
    #expect(fixture.store.loadConfig().video_path == desktopURL.path)
    #expect(fixture.store.loadLockScreenOnlySource() == fixture.videoURL.standardizedFileURL)

    try await controller.syncLockScreenSaver()
    #expect(fixture.store.status().lock_screen_only == true)
    #expect(installer.installedVideoURL == fixture.videoURL)
}

@Test func legacySyncStopsLockOnlyAgentAndClearsRuntimeState() async throws {
    let fixture = try NativeRuntimeFixture("legacy-sync-lock-only-agent")
    defer { fixture.cleanup() }

    let desktopURL = fixture.root.appendingPathComponent("desktop.mp4")
    try Data([7, 8, 9]).write(to: desktopURL)
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: desktopURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)

    let agent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)
    #expect(FileManager.default.fileExists(atPath: fixture.store.daemonIdentityURL.path))
    #expect(fixture.store.processIsAlive(pid: Int(agent.processIdentifier)))
    fixture.store.markLockScreenOnlyAgent(true)
    try fixture.store.saveCommand(WallpaperRuntimeCommand(action: .reload))
    try fixture.store.saveHealth(
        DaemonHealth(available: true, fresh: true, suspicious: false)
    )

    let installer = RecordingLockScreenSaverInstaller()
    let legacyPlatform = LegacyMacOSAdapter(
        installer: installer,
        isAvailable: true
    )
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: legacyPlatform
    )

    try await controller.syncLockScreenSaver()

    #expect(installer.installedVideoURL == fixture.videoURL)
    #expect(fixture.store.isLockScreenOnlyAgent() == false)
    #expect(fixture.store.loadPID() == nil)
    #expect(fixture.store.loadCommand() == nil)
    #expect(fixture.store.loadHealth() == nil)
    #expect(fixture.store.isLockScreenAgentReady() == false)
}

@Test func syncFallsBackWhenLockScreenAssetProviderIsUnavailable() async throws {
    let fixture = try NativeRuntimeFixture("sync-unavailable-lock-screen-asset")
    defer { fixture.cleanup() }

    let desktopURL = fixture.root.appendingPathComponent("desktop.mp4")
    try Data([2, 4, 6]).write(to: desktopURL)
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: desktopURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)

    let installer = RecordingLockScreenSaverInstaller()
    installer.lockScreenOnlyStatusOverride = LockScreenOnlyGenerationStatus(
        installed: true,
        sourceMatches: true,
        assetValid: true,
        providerAvailable: false,
        providerRunning: false,
        wallpaperStoreValid: true,
        screenSaverSelected: true
    )
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    try await controller.syncLockScreenSaver()

    #expect(installer.installedVideoURL == fixture.videoURL)
    #expect(fixture.store.loadConfig().video_path == desktopURL.path)
    #expect(fixture.store.loadLockScreenOnlySource() == fixture.videoURL.standardizedFileURL)
    #expect(fixture.store.status().lock_screen_only == true)
}

@Test func syncCleansLockOnlyAgentWhenSourceIsMissing() async throws {
    let fixture = try NativeRuntimeFixture("sync-missing-lock-only-source")
    defer { fixture.cleanup() }

    try fixture.store.saveConfig(
        ControlConfig(
            video_path: "",
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    try fixture.store.saveLockScreenOnlySource(
        fixture.root.appendingPathComponent("missing.mp4")
    )

    let agent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)
    #expect(FileManager.default.fileExists(atPath: fixture.store.daemonIdentityURL.path))
    #expect(fixture.store.processIsAlive(pid: Int(agent.processIdentifier)))
    fixture.store.markLockScreenOnlyAgent(true)
    try fixture.store.saveCommand(WallpaperRuntimeCommand(action: .reload))
    try fixture.store.saveHealth(
        DaemonHealth(available: true, fresh: true, suspicious: false)
    )

    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    try await controller.syncLockScreenSaver()

    #expect(fixture.store.loadLockScreenOnlySource() == nil)
    #expect(fixture.store.isLockScreenOnlyAgent() == false)
    #expect(fixture.store.loadPID() == nil)
    #expect(fixture.store.loadCommand() == nil)
    #expect(fixture.store.loadHealth() == nil)
    #expect(fixture.store.isLockScreenAgentReady() == false)
}

@Test func syncCleansLockOnlyAgentWhenLockScreenIsDisabled() async throws {
    let fixture = try NativeRuntimeFixture("sync-disabled-lock-screen")
    defer { fixture.cleanup() }

    try fixture.store.saveConfig(
        ControlConfig(
            video_path: fixture.videoURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: false
        )
    )
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)

    let agent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)
    fixture.store.markLockScreenOnlyAgent(true)
    try fixture.store.saveCommand(WallpaperRuntimeCommand(action: .reload))
    try fixture.store.saveHealth(
        DaemonHealth(available: true, fresh: true, suspicious: false)
    )

    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller()
    )

    try await controller.syncLockScreenSaver()

    #expect(fixture.store.loadLockScreenOnlySource() == fixture.videoURL.standardizedFileURL)
    #expect(!fixture.store.isLockScreenOnlyMode())
    #expect(fixture.store.isLockScreenOnlyAgent() == false)
    #expect(fixture.store.loadPID() == nil)
    #expect(fixture.store.loadCommand() == nil)
    #expect(fixture.store.loadHealth() == nil)
    #expect(fixture.store.isLockScreenAgentReady() == false)
}

@Test func enablingLockScreenOnLegacyPlatformKeepsLockOnlySource() async throws {
    let fixture = try NativeRuntimeFixture("legacy-enable-lock-only-migration")
    defer { fixture.cleanup() }

    let desktopURL = fixture.root.appendingPathComponent("desktop.mp4")
    try Data([4, 5, 6]).write(to: desktopURL)
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: desktopURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: false
        )
    )
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    try Data("{}".utf8).write(to: fixture.store.appSupportURL
        .appendingPathComponent("wallpaper_backup.json"))

    let installer = RecordingLockScreenSaverInstaller()
    let legacyPlatform = LegacyMacOSAdapter(
        installer: installer,
        isAvailable: true
    )
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: legacyPlatform
    )

    _ = try await controller.setShowOnLockScreen(true)

    #expect(installer.installedVideoURL == fixture.videoURL)
    #expect(fixture.store.loadConfig().video_path == desktopURL.path)
    #expect(fixture.store.loadConfig().show_on_lock_screen == true)
    #expect(
        fixture.store.loadLockScreenOnlySource()
            == fixture.videoURL.standardizedFileURL
    )
}

@Test func nativeLockScreenOnlyReplacesRunningDesktopAgent() async throws {
    let fixture = try NativeRuntimeFixture("lock-screen-only-running")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    let desktopAgent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(desktopAgent) }
    try fixture.store.savePID(desktopAgent.processIdentifier)
    let desktopAgentPID = fixture.store.loadPID()
    #expect(desktopAgentPID != nil)
    #expect(fixture.store.isLockScreenOnlyAgent() == false)

    _ = try await controller.installLockScreenVideo(fixture.videoURL, placement: .alone)

    #expect(fixture.store.isLockScreenOnlyAgent())
    #expect(fixture.store.loadPID() != desktopAgentPID)
    #expect(fixture.store.processIsAlive(pid: fixture.store.loadPID()))
}

@Test func nativeSetSpeedAndScaleUpdateConfigAndCommand() async throws {
    let fixture = try NativeRuntimeFixture("settings")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    let videoURL = fixture.root.appendingPathComponent("settings-video.mp4")
    try await writeTestVideo(to: videoURL)
    _ = try await controller.start(videoURL: videoURL, speed: 1.0)
    _ = try await controller.setSpeed(2.25)
    _ = try await controller.setScaleMode(.fit)
    let config = fixture.store.loadConfig()
    let command = fixture.store.loadCommand()

    #expect(config.playback_speed == 2.25)
    #expect(installer.playbackSpeedUpdates.count == 1)
    #expect(installer.playbackSpeedUpdates.first?.0 == videoURL)
    #expect(installer.playbackSpeedUpdates.first?.1 == 2.25)
    #expect(config.scale_mode == WallpaperScaleMode.fit.rawValue)
    #expect(installer.scaleModeUpdates.count == 1)
    #expect(installer.scaleModeUpdates.first?.0 == videoURL)
    #expect(installer.scaleModeUpdates.first?.1 == .fit)
    #expect(command?.action == .update)
    #expect(command?.config?.scale_mode == WallpaperScaleMode.fit.rawValue)
}

@Test func nativeSetSpeedUpdatesDedicatedLockScreenOnlyRoute() async throws {
    let fixture = try NativeRuntimeFixture("lock-only-speed")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    let videoURL = fixture.root.appendingPathComponent("lock-only-speed.mp4")
    try await writeTestVideo(to: videoURL)

    _ = try await controller.installLockScreenVideo(videoURL, placement: .alone)
    _ = try await controller.setSpeed(0.5)

    #expect(installer.playbackSpeedUpdates.count == 1)
    #expect(installer.playbackSpeedUpdates.first?.0 == videoURL)
    #expect(installer.playbackSpeedUpdates.first?.1 == 0.5)
    #expect(fixture.store.loadConfig().playback_speed == 0.5)
    #expect(fixture.store.loadCommand()?.action == .update)
}

@Test func nativeScaleModeFailureRestoresPreviousDesktopConfiguration() async throws {
    let fixture = try NativeRuntimeFixture("scale-rollback")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    _ = try await controller.start(videoURL: fixture.videoURL, speed: 1.0)
    #expect(fixture.store.loadConfig().scale_mode == WallpaperScaleMode.fill.rawValue)

    installer.scaleModeUpdateError = .scaleModeUpdateFailed
    await expectAsyncThrowing(TestInstallerError.self) {
        _ = try await controller.setScaleMode(.stretch)
    }

    #expect(fixture.store.loadConfig().scale_mode == WallpaperScaleMode.fill.rawValue)
    #expect(fixture.store.loadCommand()?.config?.scale_mode == WallpaperScaleMode.fill.rawValue)
    #expect(installer.scaleModeUpdates.last?.1 == .stretch)
}

@Test func nativeStopPausesButClearTerminatesHelper() async throws {
    let fixture = try NativeRuntimeFixture("stop-clear")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    installer.requiresNativeBridge = true
    installer.requiresSessionPromotion = true
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer,
        nativeBridgeCapabilitiesOverride: NativeLockScreenBridgeCapabilities(
            availability: .available
        )
    )
    let videoURL = fixture.root.appendingPathComponent("wallpaper.mp4")
    try await writeTestVideo(to: videoURL)
    let started = try await controller.start(videoURL: videoURL, speed: 1.0)
    #expect(fixture.store.processIsAlive(pid: started.pid))

    let stopped = try controller.stop()
    #expect(stopped.paused == true)
    #expect(fixture.store.loadCommand()?.action == .pause)

    let cleared = try await controller.clearWallpaper()
    #expect(cleared.running == false)
    #expect(cleared.wallpaper_restored != nil)
    #expect(fixture.store.processIsAlive(pid: started.pid) == false)
    #expect(fixture.store.loadCommand() == nil)
    #expect(fixture.store.loadConfig().video_path.isEmpty)
    #expect(
        fixture.store.loadConfig().show_on_lock_screen == true
    )
    #expect(fixture.store.loadPID() == nil)
    #expect(fixture.store.isLockScreenOnlyAgent() == false)
    #expect(fixture.store.loadLockScreenOnlySource() == nil)
    #expect(installer.isInstalled == false)
}

@Test func nativeSharedRemoveKeepsAuraCoverUntilUninstallCommits() async throws {
    let fixture = try NativeRuntimeFixture("shared-remove-cover-order")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    installer.requiresNativeBridge = true
    installer.requiresSessionPromotion = true
    installer.runtimeAliveProbe = {
        guard let pid = fixture.store.loadPID() else { return false }
        return fixture.store.processIsAlive(pid: pid)
    }
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer,
        nativeBridgeCapabilitiesOverride: NativeLockScreenBridgeCapabilities(
            availability: .available
        )
    )

    let started = try await controller.start(
        videoURL: fixture.videoURL,
        speed: 1.0
    )
    #expect(fixture.store.processIsAlive(pid: started.pid))
    #expect(installer.desktopAgentInstallCallCount == 1)

    _ = try await controller.clearWallpaper()

    #expect(installer.runtimeAliveDuringUninstall == true)
    #expect(installer.preservingUninstallCallCount == 1)
    #expect(fixture.store.loadPID() == nil)
    #expect(fixture.store.loadConfig().show_on_lock_screen == true)
}

// Restoring the user's wallpaper restarts WallpaperAgent on every route. Its
// replacement needs a moment to draw, and AuraFlow has to cover that moment.
private enum RemoveRoute: CaseIterable { case legacy, nativeShared, nativeIsolated }

@Test(arguments: RemoveRoute.allCases, [true, false])
private func removeKeepsTheWallpaperUntilTheSystemOneIsDrawn(
    route: RemoveRoute, showsOnLockScreen: Bool
) async throws {
    let usesNativeBridge = route != .legacy
    let fixture = try NativeRuntimeFixture("remove-covers-until-drawn")
    defer { fixture.cleanup() }
    let store = fixture.store
    var config = store.loadConfig()
    config.show_on_lock_screen = showsOnLockScreen
    try store.saveConfig(config)
    let installer = RecordingLockScreenSaverInstaller()
    installer.requiresNativeBridge = usesNativeBridge
    installer.requiresSessionPromotion = route == .nativeIsolated
    let events = OSAllocatedUnfairLock<[String]>(initialState: [])
    installer.onUninstall = { events.withLock { $0.append("restore") } }
    let storeAccess = RuntimeStoreAccess(store)
    let controller = try NativeWallpaperController(
        store: store, helperURL: fixture.helperURL, lockScreenSaverInstaller: installer,
        nativeBridgeCapabilitiesOverride: usesNativeBridge ? .init(availability: .available) : nil,
        systemWallpaperHandoff: {
            events.withLock { $0.append("capture") }
            return {
                let alive = storeAccess.agentIsAlive
                events.withLock { $0.append(alive ? "drawn-while-covered" : "drawn-while-exposed") }
            }
        }
    )
    let started = try await controller.start(videoURL: fixture.videoURL, speed: 1)
    #expect(store.processIsAlive(pid: started.pid))
    let removed = try await controller.clearWallpaper()

    let recorded = events.withLock { $0 }
    #expect(recorded.first == "capture" && recorded.last == "drawn-while-covered")
    #expect(!recorded.contains("drawn-while-exposed"))
    #expect(!removed.running && !store.processIsAlive(pid: started.pid))
    #expect(store.loadCommand() == nil && store.loadPID() == nil)
    #expect(store.loadConfig().video_path.isEmpty)
    #expect(store.loadConfig().show_on_lock_screen == showsOnLockScreen)
}

@Test(arguments: [true, false])
func failedRemoveKeepsTheVisibleWallpaperRunning(usesNativeBridge: Bool) async throws {
    let fixture = try NativeRuntimeFixture("failed-remove-keeps-cover")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    installer.requiresNativeBridge = usesNativeBridge
    let waits = OSAllocatedUnfairLock(initialState: 0)
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL, lockScreenSaverInstaller: installer,
        nativeBridgeCapabilitiesOverride: usesNativeBridge ? .init(availability: .available) : nil,
        systemWallpaperHandoff: { { waits.withLock { $0 += 1 } } }
    )
    let started = try await controller.start(videoURL: fixture.videoURL, speed: 1)
    installer.uninstallError = .uninstallFailed
    await expectAsyncThrowing(TestInstallerError.self) { _ = try await controller.clearWallpaper() }
    #expect(fixture.store.loadPID() == started.pid)
    #expect(fixture.store.processIsAlive(pid: started.pid))
    #expect(fixture.store.loadConfig().video_path == fixture.videoURL.path)
    #expect(waits.withLock { $0 } == 0)
}

@Test func switchingToLockScreenOnlyKeepsTheDesktopCoveredUntilDrawn() async throws {
    let fixture = try NativeRuntimeFixture("lock-only-covers-until-drawn")
    defer { fixture.cleanup() }
    let store = fixture.store
    let coveredDuringWait = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    let storeAccess = RuntimeStoreAccess(store)
    let controller = try NativeWallpaperController(
        store: store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller(),
        systemWallpaperHandoff: {
            {
                let alive = storeAccess.agentIsAlive
                coveredDuringWait.withLock { $0.append(alive) }
            }
        }
    )
    let started = try await controller.start(videoURL: fixture.videoURL, speed: 1)
    _ = try await controller.installLockScreenVideo(fixture.videoURL, placement: .alone)
    #expect(coveredDuringWait.withLock { $0 } == [true])
    #expect(!store.processIsAlive(pid: started.pid))
    #expect(store.isLockScreenOnlyAgent())
    // Lock-only never owned the Desktop, so there is nothing left to cover.
    _ = try await controller.clearWallpaper()
    #expect(coveredDuringWait.withLock { $0 } == [true])
}

@Test func nativeRemovePreservesExplicitlyDisabledLockScreenPreference() async throws {
    let fixture = try NativeRuntimeFixture("remove-preserves-disabled-lock-screen")
    defer { fixture.cleanup() }

    try fixture.store.saveConfig(
        ControlConfig(
            video_path: fixture.videoURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: false
        )
    )
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller()
    )

    _ = try await controller.start(videoURL: fixture.videoURL, speed: nil)
    _ = try await controller.clearWallpaper()

    #expect(fixture.store.loadConfig().video_path.isEmpty)
    #expect(fixture.store.loadConfig().show_on_lock_screen == false)
}

@Test func nativeStopPausesLockScreenOnlyWithoutUninstalling() async throws {
    let fixture = try NativeRuntimeFixture("stop-lock-screen-only")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    let videoURL = fixture.root.appendingPathComponent("wallpaper.mp4")
    try Data([0, 1, 2, 3]).write(to: videoURL)
    try await installer.installLockScreenOnly(videoURL: videoURL)
    try fixture.store.saveLockScreenOnlySource(videoURL)
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    let agent = Process()
    agent.executableURL = fixture.helperURL
    try agent.run()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)
    fixture.store.markLockScreenOnlyAgent(true)

    let stopped = try controller.stop()

    #expect(stopped.running == false)
    #expect(stopped.paused == true)
    #expect(fixture.store.loadCommand()?.action == .pause)
    #expect(installer.uninstallCallCount == 0)
    #expect(installer.isInstalled)
    #expect(
        fixture.store.processIsAlive(pid: Int(agent.processIdentifier))
    )
}

@Test func nativeResumeRestoresLockScreenOnlyPlaybackWithoutDesktopVideoPath() async throws {
    let fixture = try NativeRuntimeFixture("resume-lock-screen-only")
    defer { fixture.cleanup() }

    let videoURL = fixture.root.appendingPathComponent("lock-screen-only.mp4")
    try await writeTestVideo(to: videoURL)
    let installer = RecordingLockScreenSaverInstaller()
    try await installer.installLockScreenOnly(videoURL: videoURL)
    try fixture.store.saveLockScreenOnlySource(videoURL)
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: "",
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    fixture.store.markPaused(true)

    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    let resumed = try controller.resume()

    #expect(resumed.paused == false)
    #expect(resumed.lock_screen_only == true)
    #expect(fixture.store.loadConfig().video_path.isEmpty)
    #expect(fixture.store.loadCommand()?.action == .resume)
    #expect(fixture.store.isLockScreenOnlyAgent())
    #expect(fixture.store.processIsAlive(pid: fixture.store.loadPID()))
}

@Test func legacyResumeClearsPauseMarkerAndNotifiesScreenSaver() async throws {
    let fixture = try NativeRuntimeFixture("resume-legacy-lock-screen-only")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    installer.supportsSecureLockScreen = false
    try await installer.installLockScreenOnly(videoURL: fixture.videoURL)
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    fixture.store.markPaused(true)

    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    let resumed = try controller.resume()

    #expect(resumed.paused == false)
    #expect(resumed.lock_screen_only == true)
    #expect(fixture.store.isPaused() == false)
    #expect(fixture.store.loadCommand() == nil)
    #expect(fixture.store.isLockScreenOnlyAgent() == false)
}

@Test func nativeStopIsNoOpForStaticDesktopWallpaper() async throws {
    let fixture = try NativeRuntimeFixture("stop-static-desktop")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: fixture.videoURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: false
        )
    )
    let agent = Process()
    agent.executableURL = fixture.helperURL
    try agent.run()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)

    let stopped = try controller.stop()

    #expect(stopped.paused == false)
    #expect(fixture.store.loadCommand() == nil)
    #expect(fixture.store.processIsAlive(pid: Int(agent.processIdentifier)))
}

@Test func nativeStopIsNoOpForStaticLockScreenWallpaper() async throws {
    let fixture = try NativeRuntimeFixture("stop-static-lock-screen-only")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    try await installer.installLockScreenOnly(videoURL: fixture.videoURL)
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    let agent = Process()
    agent.executableURL = fixture.helperURL
    try agent.run()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)
    fixture.store.markLockScreenOnlyAgent(true)

    let stopped = try controller.stop()

    #expect(stopped.paused == false)
    #expect(fixture.store.loadCommand() == nil)
    #expect(installer.uninstallCallCount == 0)
    #expect(installer.isInstalled)
}

@Test func nativeLockScreenOnlyRemoveDiscardsOldDesktopBackup() async throws {
    let fixture = try NativeRuntimeFixture("remove-lock-screen-only")
    defer { fixture.cleanup() }

    let installer = RecordingLockScreenSaverInstaller()
    try await installer.installLockScreenOnly(videoURL: fixture.videoURL)
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    let oldDesktopURL = fixture.root.appendingPathComponent("old.jpg")
    try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: oldDesktopURL)
    let backupURL = fixture.store.appSupportURL
        .appendingPathComponent("wallpaper_backup.json")
    let backupData = try JSONSerialization.data(
        withJSONObject: ["display": oldDesktopURL.path]
    )
    try backupData.write(to: backupURL)
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    let removed = try await controller.clearWallpaper()

    #expect(removed.wallpaper_restored == false)
    #expect(installer.uninstallCallCount == 1)
    #expect(installer.preservingUninstallCallCount == 1)
    #expect(!FileManager.default.fileExists(atPath: backupURL.path))
    #expect(FileManager.default.fileExists(atPath: oldDesktopURL.path))
}

@Test func nativeStartIgnoresStaleTerminateCommandFromPreviousClear() async throws {
    let fixture = try NativeRuntimeFixture("stale-terminate")
    defer { fixture.cleanup() }

    try fixture.store.saveCommand(WallpaperRuntimeCommand(action: .terminate))

    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller()
    )
    let status = try await controller.start(videoURL: fixture.videoURL, speed: 1.0)

    #expect(status.running)
    #expect(status.paused == false)
    #expect(status.pid != nil)
    #expect(fixture.store.processIsAlive(pid: status.pid))
    #expect(fixture.store.loadCommand()?.action == .rearmLockScreen)
}

@Test func nativeAutostartPlistPointsToSwiftHelper() async throws {
    let fixture = try NativeRuntimeFixture("autostart")
    defer { fixture.cleanup() }

    try fixture.store.saveConfig(
        ControlConfig(
            video_path: fixture.videoURL.path,
            playback_speed: 1.0,
            volume: 0,
            autostart: false
        )
    )
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller()
    )
    _ = try controller.setAutostart(true)
    let plist = try String(contentsOf: fixture.store.launchAgentURL, encoding: .utf8)

    #expect(plist.contains(fixture.helperURL.path))
    #expect(plist.contains("--config"))
    #expect(plist.contains(fixture.store.configURL.path))
}

@Test func nativeStartAndReapplyWorkWithLoginDisabledAndCheckboxPreservesLivePID() async throws {
    let fixture = try NativeRuntimeFixture("login-independent-playback")
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(.init(video_path: fixture.videoURL.path, playback_speed: 1,
        autostart: false, show_on_lock_screen: false))
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller())
    let started = try await controller.start(videoURL: fixture.videoURL, speed: 1)
    #expect(started.running)
    #expect(started.config.autostart == false)
    #expect(!fixture.store.launchAgentPlistExists())
    let pid = try #require(started.pid)
    let enabled = try controller.setAutostart(true)
    #expect(enabled.running)
    #expect(enabled.pid == pid)
    let disabled = try controller.setAutostart(false)
    #expect(disabled.running)
    #expect(disabled.pid == pid)
    #expect(!fixture.store.launchAgentPlistExists())
    let reapplied = try await controller.start(videoURL: fixture.videoURL, speed: 1)
    #expect(reapplied.running)
    #expect(reapplied.config.autostart == false)
    #expect(!fixture.store.launchAgentPlistExists())
}

@Test func unchangedLaunchAgentDoesNotRestartLoadedService() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlowLaunchAgentNoOp-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    var launchctlCalls: [[String]] = []
    let store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support"),
        launchAgentURL: root.appendingPathComponent("LaunchAgents/agent.plist"),
        launchctlRunner: { arguments in
            launchctlCalls.append(arguments)
            return LaunchctlResult(succeeded: true, output: "state = running")
        }
    )

    try store.enableLaunchAgent(helperPath: "/tmp/AuraWallpaperAgent")
    launchctlCalls.removeAll()
    try store.enableLaunchAgent(helperPath: "/tmp/AuraWallpaperAgent")

    #expect(launchctlCalls == [["print", "gui/\(getuid())/com.andrijvergeles.auraflow"]])
}

@Test func waitingLaunchAgentStartsWithoutBeingUnloaded() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlowLaunchAgentWaiting-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    var launchctlCalls: [[String]] = []
    let store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support"),
        launchAgentURL: root.appendingPathComponent("LaunchAgents/agent.plist"),
        launchctlRunner: { arguments in
            launchctlCalls.append(arguments)
            if arguments.first == "print" {
                return LaunchctlResult(succeeded: true, output: "state = waiting")
            }
            return LaunchctlResult(succeeded: true)
        }
    )

    try store.enableLaunchAgent(helperPath: "/tmp/AuraWallpaperAgent")
    launchctlCalls.removeAll()
    try store.enableLaunchAgent(helperPath: "/tmp/AuraWallpaperAgent")

    #expect(
        launchctlCalls == [
            ["print", "gui/\(getuid())/com.andrijvergeles.auraflow"],
            ["kickstart", "gui/\(getuid())/com.andrijvergeles.auraflow"]
        ]
    )
}

@Test func failedLaunchAgentRemovalRestoresAndReloadsService() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlowLaunchAgentRemovalFailure-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    var launchctlCalls: [[String]] = []
    let removalError = NSError(
        domain: "AuraFlowTests",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "permission denied"]
    )
    let store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support"),
        launchAgentURL: root.appendingPathComponent("LaunchAgents/agent.plist"),
        launchctlRunner: { arguments in
            launchctlCalls.append(arguments)
            return LaunchctlResult(succeeded: true)
        },
        launchAgentFileRemover: { _ in
            throw removalError
        }
    )
    try store.ensureDirectories()
    let previousPlist = Data("previous launch agent".utf8)
    try previousPlist.write(to: store.launchAgentURL, options: .atomic)

    do {
        try store.disableLaunchAgent()
        Issue.record("Expected LaunchAgent removal to fail")
    } catch {
        #expect(error.localizedDescription.contains("permission denied"))
        #expect(error.localizedDescription.contains("previous service restored"))
    }
    #expect(try Data(contentsOf: store.launchAgentURL) == previousPlist)
    #expect(
        launchctlCalls == [
            ["bootout", "gui/\(getuid())/com.andrijvergeles.auraflow"],
            ["bootstrap", "gui/\(getuid())", store.launchAgentURL.path]
        ]
    )
}

@Test func launchAgentRemovalRollbackFailureIncludesBothErrors() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlowLaunchAgentRemovalRollbackFailure-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let removalError = NSError(
        domain: "AuraFlowTests",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "permission denied"]
    )
    let store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support"),
        launchAgentURL: root.appendingPathComponent("LaunchAgents/agent.plist"),
        launchctlRunner: { arguments in
            if arguments.first == "bootstrap" {
                return LaunchctlResult(
                    succeeded: false,
                    output: "bootstrap denied",
                    terminationStatus: 1
                )
            }
            return LaunchctlResult(succeeded: true)
        },
        launchAgentFileRemover: { _ in
            throw removalError
        }
    )
    try store.ensureDirectories()
    try Data("previous launch agent".utf8)
        .write(to: store.launchAgentURL, options: .atomic)

    do {
        try store.disableLaunchAgent()
        Issue.record("Expected LaunchAgent removal to fail")
    } catch {
        #expect(error.localizedDescription.contains("permission denied"))
        #expect(error.localizedDescription.contains("bootstrap denied"))
        #expect(error.localizedDescription.contains("rollback failed"))
    }
}

@Test func launchAgentBootstrapFailureIsSurfaced() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlowLaunchAgentFailure-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support"),
        launchAgentURL: root.appendingPathComponent("LaunchAgents/agent.plist"),
        launchctlRunner: { arguments in
            if arguments.first == "bootstrap" {
                return LaunchctlResult(
                    succeeded: false,
                    output: "Operation not permitted",
                    terminationStatus: 1
                )
            }
            return LaunchctlResult(succeeded: true)
        }
    )

    #expect(throws: WallpaperRuntimeError.self) {
        try store.enableLaunchAgent(helperPath: "/tmp/AuraWallpaperAgent")
    }
    #expect(FileManager.default.fileExists(atPath: store.launchAgentURL.path) == false)
}

@Test func launchAgentBootstrapFailureRestoresAndReloadsPreviousService() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlowLaunchAgentRollback-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    var bootstrapCount = 0
    let store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support"),
        launchAgentURL: root.appendingPathComponent("LaunchAgents/agent.plist"),
        launchctlRunner: { arguments in
            if arguments.first == "bootstrap" {
                bootstrapCount += 1
                return LaunchctlResult(
                    succeeded: bootstrapCount > 1,
                    output: bootstrapCount > 1 ? "restored" : "new bootstrap failed",
                    terminationStatus: bootstrapCount > 1 ? 0 : 1
                )
            }
            return LaunchctlResult(succeeded: true)
        }
    )
    try store.ensureDirectories()
    let previousPlist = Data("previous launch agent".utf8)
    try previousPlist.write(to: store.launchAgentURL, options: .atomic)

    #expect(throws: WallpaperRuntimeError.self) {
        try store.enableLaunchAgent(helperPath: "/tmp/AuraWallpaperAgent")
    }
    #expect(bootstrapCount == 2)
    #expect(try Data(contentsOf: store.launchAgentURL) == previousPlist)
}

@Test func launchAgentWriteFailureRestoresAndReloadsPreviousService() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlowLaunchAgentWriteRollback-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let launchAgentURL = root.appendingPathComponent("LaunchAgents/agent.plist")
    var launchctlCalls: [[String]] = []
    let runner: LaunchctlRunner = { arguments in
        launchctlCalls.append(arguments)
        if arguments.first == "print" {
            return LaunchctlResult(succeeded: true, output: "state = running")
        }
        return LaunchctlResult(succeeded: true, output: "restored")
    }
    let writeError = NSError(
        domain: "AuraFlowTests",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "read-only file system"]
    )
    var writeCount = 0
    let store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support"),
        launchAgentURL: launchAgentURL,
        launchctlRunner: runner
    )
    try store.ensureDirectories()
    let previousPlist = Data("previous launch agent".utf8)
    try previousPlist.write(to: launchAgentURL, options: .atomic)

    let manager = LaunchAgentManager(
        store: store,
        launchAgentURL: launchAgentURL,
        launchctlRunner: runner,
        launchAgentFileWriter: { data, url in
            writeCount += 1
            if writeCount == 1 {
                throw writeError
            }
            try data.write(to: url, options: .atomic)
        }
    )

    do {
        try manager.enableLaunchAgent(helperPath: "/tmp/AuraWallpaperAgent")
        Issue.record("Expected LaunchAgent plist write to fail")
    } catch {
        #expect(error.localizedDescription.contains("read-only file system"))
        #expect(!error.localizedDescription.contains("rollback failed"))
    }

    #expect(writeCount == 2)
    #expect(try Data(contentsOf: launchAgentURL) == previousPlist)
    #expect(
        launchctlCalls == [
            ["print", "gui/\(getuid())/com.andrijvergeles.auraflow"],
            ["bootout", "gui/\(getuid())/com.andrijvergeles.auraflow"],
            ["bootstrap", "gui/\(getuid())", launchAgentURL.path]
        ]
    )
}

@Test func launchAgentRollbackFailureIsIncludedInTheReportedError() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlowLaunchAgentRollbackFailure-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support"),
        launchAgentURL: root.appendingPathComponent("LaunchAgents/agent.plist"),
        launchctlRunner: { arguments in
            if arguments.first == "bootstrap" {
                return LaunchctlResult(
                    succeeded: false,
                    output: "bootstrap failed",
                    terminationStatus: 1
                )
            }
            return LaunchctlResult(succeeded: true)
        }
    )
    try store.ensureDirectories()
    try Data("previous launch agent".utf8)
        .write(to: store.launchAgentURL, options: .atomic)

    do {
        try store.enableLaunchAgent(helperPath: "/tmp/AuraWallpaperAgent")
        Issue.record("Expected LaunchAgent bootstrap to fail")
    } catch {
        #expect(error.localizedDescription.contains("Could not start the AuraFlow LaunchAgent"))
        #expect(error.localizedDescription.contains("rollback failed"))
        #expect(error.localizedDescription.contains("restore LaunchAgent"))
    }
}

@Test func statusDistinguishesLaunchAgentFileAndServiceState() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("AuraFlowLaunchAgentStatus-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support"),
        launchAgentURL: root.appendingPathComponent("LaunchAgents/agent.plist"),
        launchctlRunner: { _ in
            LaunchctlResult(
                succeeded: true,
                output: "state = waiting"
            )
        }
    )
    try store.ensureDirectories()
    try Data("plist".utf8).write(to: store.launchAgentURL, options: .atomic)

    let status = store.status()
    #expect(status.autostart == false)
    #expect(status.autostart_plist_exists == true)
    #expect(status.autostart_service_loaded == true)
    #expect(status.autostart_service_running == false)
}

@Test func autostartValidationDoesNotPersistAnInvalidConfiguration() async throws {
    let fixture = try NativeRuntimeFixture("autostart-invalid")
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(
        ControlConfig(video_path: "", playback_speed: 1.0, autostart: false)
    )
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller()
    )

    #expect(throws: NativeWallpaperControllerError.self) {
        try controller.setAutostart(true)
    }
    #expect(fixture.store.loadConfig().autostart == false)
    #expect(FileManager.default.fileExists(atPath: fixture.store.launchAgentURL.path) == false)
}

@Test func startValidationPreservesTheExistingLockScreenOnlyAgent() async throws {
    let fixture = try NativeRuntimeFixture("start-validation-preserves-lock-only")
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: fixture.videoURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    let agent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)
    fixture.store.markLockScreenOnlyAgent(true)

    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller()
    )
    let missingURL = fixture.root.appendingPathComponent("missing.mp4")

    await expectAsyncThrowing(NativeWallpaperControllerError.self) {
        _ = try await controller.start(videoURL: missingURL, speed: 1.0)
    }
    #expect(fixture.store.isLockScreenOnlyAgent())
    #expect(fixture.store.loadLockScreenOnlySource() == fixture.videoURL.standardizedFileURL)
    #expect(fixture.store.loadConfig().video_path == fixture.videoURL.path)
    #expect(fixture.store.processIsAlive(pid: Int(agent.processIdentifier)))
}

@Test func failedStartRestoresThePreviousLockScreenOnlyRoute() async throws {
    let fixture = try NativeRuntimeFixture("start-rollback-lock-only")
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: fixture.videoURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    try fixture.store.saveCommand(WallpaperRuntimeCommand(action: .pause))
    try fixture.store.saveHealth(
        DaemonHealth(
            available: true,
            fresh: true,
            suspicious: false,
            reason: "before-start",
            paused: true
        )
    )
    fixture.store.markPaused(true)
    let agent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)
    fixture.store.markLockScreenOnlyAgent(true)

    let installer = RecordingLockScreenSaverInstaller()
    installer.failNextDesktopInstall = true
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    await expectAsyncThrowing(TestInstallerError.self) {
        _ = try await controller.start(videoURL: fixture.videoURL, speed: 1.0)
    }
    #expect(fixture.store.isLockScreenOnlyAgent())
    #expect(fixture.store.loadLockScreenOnlySource() == fixture.videoURL.standardizedFileURL)
    #expect(installer.installedLockScreenOnlyVideoURL == fixture.videoURL)
    #expect(fixture.store.isPaused())
    #expect(fixture.store.loadCommand()?.action == .pause)
    #expect(fixture.store.processIsAlive(pid: fixture.store.loadPID()))
}

@Test func diskFullDuringStartRollbackTerminatesSpawnedAgent() async throws {
    let failureGate = PIDPersistenceFailureGate()
    let fixture = try NativeRuntimeFixture(
        "start-rollback-disk-full",
        pidPersistenceFailureProvider: { pid in
            guard let error = failureGate.error else {
                return nil
            }
            failureGate.failedPID = Int(pid)
            return error
        }
    )
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: fixture.videoURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    let previousAgent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(previousAgent) }
    try fixture.store.savePID(previousAgent.processIdentifier)
    fixture.store.markLockScreenOnlyAgent(true)

    let installer = RecordingLockScreenSaverInstaller()
    installer.failNextDesktopInstall = true
    installer.onInstallLockScreenOnly = {
        failureGate.error = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteOutOfSpaceError,
            userInfo: [NSLocalizedDescriptionKey: "No space left on device"]
        )
    }
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    do {
        _ = try await controller.start(
            videoURL: fixture.videoURL,
            speed: 1.0
        )
        Issue.record("Expected Start to fail")
    } catch {
        #expect(error.localizedDescription.contains("No space left on device"))
        #expect(error.localizedDescription.contains("rollback failed"))
    }

    let pid = try #require(failureGate.failedPID)
    #expect(fixture.store.loadPID() == nil)
    #expect(fixture.store.processIsAlive(pid: pid) == false)
}

@Test func failedStartReportsAnIncompleteRollback() async throws {
    let fixture = try NativeRuntimeFixture("start-rollback-failure")
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(
        ControlConfig(
            video_path: fixture.videoURL.path,
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    let agent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)
    fixture.store.markLockScreenOnlyAgent(true)

    let installer = RecordingLockScreenSaverInstaller()
    installer.installError = .installFailed
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    do {
        _ = try await controller.start(videoURL: fixture.videoURL, speed: 1.0)
        Issue.record("Expected Start to fail")
    } catch {
        #expect(error.localizedDescription.contains("Start failed"))
        #expect(error.localizedDescription.contains("rollback failed"))
        #expect(fixture.store.isLockScreenOnlyAgent())
        #expect(fixture.store.loadLockScreenOnlySource() == fixture.videoURL.standardizedFileURL)
    }
}

@Test func nativeAutostartPlistIncludesNativeBridgePathWhenConfigured() async throws {
    let fixture = try NativeRuntimeFixture("autostart-native-bridge")
    defer { fixture.cleanup() }

    let nativeBridgeURL = fixture.root.appendingPathComponent("AuraWallpaperNativeBridge")
    FileManager.default.createFile(
        atPath: nativeBridgeURL.path,
        contents: Data("native bridge fixture".utf8),
        attributes: [.posixPermissions: 0o755]
    )

    try fixture.store.enableLaunchAgent(
        helperPath: fixture.helperURL.path,
        nativeBridgePath: nativeBridgeURL.path
    )
    let plist = try String(contentsOf: fixture.store.launchAgentURL, encoding: .utf8)

    #expect(plist.contains("--native-bridge-path"))
    #expect(plist.contains(nativeBridgeURL.path))
}

@Test func existingAutostartPlistIsMigratedWithNativeBridgePath() async throws {
    let fixture = try NativeRuntimeFixture("autostart-migration")
    defer { fixture.cleanup() }

    try fixture.store.saveConfig(
        ControlConfig(
            video_path: fixture.videoURL.path,
            playback_speed: 1.0,
            autostart: true
        )
    )
    let legacyPlist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0">
    <dict>
      <key>ProgramArguments</key>
      <array>
        <string>/old/AuraWallpaperAgent</string>
        <string>--config</string>
        <string>/old/config.json</string>
      </array>
    </dict>
    </plist>
    """
    try legacyPlist.write(
        to: fixture.store.launchAgentURL,
        atomically: true,
        encoding: .utf8
    )
    let nativeBridgeURL = fixture.root.appendingPathComponent("AuraWallpaperNativeBridge")

    _ = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller(),
        nativeBridgeURL: nativeBridgeURL
    )
    let migratedPlist = try String(
        contentsOf: fixture.store.launchAgentURL,
        encoding: .utf8
    )

    #expect(migratedPlist.contains(fixture.helperURL.path))
    #expect(migratedPlist.contains("--native-bridge-path"))
    #expect(migratedPlist.contains(nativeBridgeURL.path))
    #expect(!migratedPlist.contains("/old/AuraWallpaperAgent"))
}

@Test func nativeLockScreenSettingInstallsSaverAndSendsPreviewCommands() async throws {
    let fixture = try NativeRuntimeFixture("lock-screen")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    _ = try await controller.start(videoURL: fixture.videoURL, speed: 1.0)
    _ = try await controller.setScaleMode(.fit)
    let videoAttributes = try FileManager.default.attributesOfItem(
        atPath: fixture.videoURL.path
    )
    let videoSize = try #require(
        videoAttributes[.size] as? NSNumber
    )
    let videoModifiedAt = try #require(
        videoAttributes[.modificationDate] as? Date
    )
    FileManager.default.createFile(
        atPath: fixture.store.lastFrameURL.path,
        contents: Data([0x89, 0x50, 0x4E, 0x47]),
        attributes: nil
    )
    let lastFrameSource = try JSONSerialization.data(
        withJSONObject: [
            "path": fixture.videoURL.standardizedFileURL.path,
            "size": videoSize.uint64Value,
            "modifiedAt": videoModifiedAt.timeIntervalSince1970,
        ],
        options: []
    )
    try lastFrameSource.write(
        to: fixture.store.lastFrameSourceURL,
        options: .atomic
    )
    _ = try await controller.setShowOnLockScreen(true)

    #expect(fixture.store.loadConfig().show_on_lock_screen == true)
    #expect(installer.installedVideoURL == fixture.videoURL)
    #expect(fixture.store.loadConfig().scale_mode == WallpaperScaleMode.fit.rawValue)
    #expect(installer.scaleModeUpdates.last?.0 == fixture.videoURL)
    #expect(installer.scaleModeUpdates.last?.1 == .fit)
    #expect(fixture.store.loadCommand()?.action == .rearmLockScreen)
    #expect(
        DaemonProcessManager(
            store: fixture.store,
            expectedExecutableURL: fixture.helperURL
        ).processStatus == .owned
    )

    _ = try controller.beginLockScreenPreview()
    #expect(fixture.store.loadCommand()?.action == .previewLock)

    _ = try controller.endLockScreenPreview()
    #expect(fixture.store.loadCommand()?.action == .previewUnlock)

    _ = try await controller.clearWallpaper()
    #expect(fixture.store.loadConfig().show_on_lock_screen == true)
    #expect(fixture.store.loadConfig().video_path.isEmpty)
    #expect(fixture.store.loadPID() == nil)
    #expect(fixture.store.isLockScreenOnlyAgent() == false)
    #expect(fixture.store.loadLockScreenOnlySource() == nil)
    #expect(installer.isInstalled == false)
    #expect(installer.uninstallCallCount == 1)
}

@Test func nativeLockScreenPreferenceCanWaitForASelectedWallpaper() async throws {
    let fixture = try NativeRuntimeFixture("lock-screen-pending")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    _ = try await controller.setShowOnLockScreen(true)

    #expect(fixture.store.loadConfig().show_on_lock_screen == true)
    #expect(installer.installedVideoURL == nil)
}

@Test func nativeLockScreenSyncIgnoresAnEmptyOrMissingSource() async throws {
    let fixture = try NativeRuntimeFixture("lock-screen-empty-sync")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store,
        helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )

    try fixture.store.saveConfig(
        ControlConfig(
            video_path: "",
            playback_speed: 1.0,
            show_on_lock_screen: true
        )
    )
    try await controller.syncLockScreenSaver()

    #expect(installer.installedVideoURL == nil)
}

@Test func runtimeNormalizationDefaultsLockScreenSettingToEnabled() async throws {
    let fixture = try NativeRuntimeFixture("legacy-lock-default")
    defer { fixture.cleanup() }

    let legacyJSON = """
    {
      "video_path": "\(fixture.videoURL.path)",
      "playback_speed": 1.0,
      "pause_on_fullscreen": true,
      "scale_mode": "fill"
    }
    """
    try Data(legacyJSON.utf8).write(
        to: fixture.store.configURL,
        options: .atomic
    )

    let config = fixture.store.loadConfig()
    #expect(config.show_on_lock_screen == true)
}

@Test func legacyRemoveStateKeepsLockScreenDisabledUntilOptIn() async throws {
    let fixture = try NativeRuntimeFixture("legacy-remove-lock-default")
    defer { fixture.cleanup() }

    let legacyJSON = """
    {
      "video_path": "",
      "playback_speed": 1.0,
      "pause_on_fullscreen": true,
      "show_on_lock_screen": false,
      "scale_mode": "fill"
    }
    """
    try Data(legacyJSON.utf8).write(
        to: fixture.store.configURL,
        options: .atomic
    )

    #expect(fixture.store.loadConfig().show_on_lock_screen == false)
}

@Test func currentLockScreenOnlyConfigMigratesToDesktopSource() async throws {
    let fixture = try NativeRuntimeFixture("config-migration")
    defer { fixture.cleanup() }

    let legacyConfig: [String: Any] = [
        "video_path": "",
        "lock_screen_path": fixture.videoURL.path,
        "lock_screen_runtime_path": fixture.videoURL.path,
        "playback_speed": 1.0,
        "volume": 0.0,
        "autostart": false,
        "blend_interpolation": false,
        "pause_on_fullscreen": true,
        "show_on_lock_screen": true,
        "lock_screen_preference_configured": true,
        "scale_mode": "fill"
    ]
    let data = try JSONSerialization.data(withJSONObject: legacyConfig)
    try data.write(to: fixture.store.configURL, options: .atomic)

    let config = fixture.store.loadConfig()
    #expect(config.video_path == fixture.videoURL.path)

    let encoded = try JSONEncoder().encode(config)
    let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(object["lock_screen_path"] == nil)
    #expect(object["lock_screen_runtime_path"] == nil)
    #expect(object["lock_screen_preference_configured"] == nil)
}

@Test func nativeStatusJSONKeepsLegacyContractShape() async throws {
    let payload = ControlStatus(
        running: true,
        config: ControlConfig(
            video_path: "/tmp/wallpaper.mp4",
            playback_speed: 1.2,
            volume: 0,
            autostart: true,
            blend_interpolation: false,
            pause_on_fullscreen: true,
            scale_mode: "fill"
        ),
        pid: 42,
        autostart: true,
        paused: false,
        health: DaemonHealth(available: true, fresh: true, suspicious: false, reason: "ok")
    )

    let data = try JSONEncoder().encode(payload)
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let config = try #require(object["config"] as? [String: Any])
    let decoded = try JSONDecoder().decode(ControlStatus.self, from: data)

    #expect(object["contract_version"] as? Int == 3)
    #expect(config["video_path"] as? String == "/tmp/wallpaper.mp4")
    #expect(config["playback_speed"] as? Double == 1.2)
    #expect(decoded.health?.reason == "ok")
}

@Test func wallpaperBackupSkipsManagedLastFrameAndWritesCurrentEntries() async throws {
    let fixture = try NativeRuntimeFixture("backup-files")
    defer { fixture.cleanup() }

    let appSupportPath = fixture.store.appSupportURL.path
    let managedPath = fixture.store.lastFrameURL.path
    let latestWallpaperURL = fixture.root.appendingPathComponent("latest-desktop.jpg")
    FileManager.default.createFile(atPath: latestWallpaperURL.path, contents: Data([1, 2, 3]), attributes: nil)

    let saved = WallpaperDesktopSupport.saveWallpaperBackup(
        appSupportPath: appSupportPath,
        wallpapers: [
            "screen-a": managedPath,
            "screen-b": latestWallpaperURL.path
        ]
    )

    #expect(saved)
    let laterWallpaperURL = fixture.root
        .appendingPathComponent("later-desktop.jpg")
    FileManager.default.createFile(
        atPath: laterWallpaperURL.path,
        contents: Data([4, 5, 6]),
        attributes: nil
    )
    #expect(
        WallpaperDesktopSupport.saveWallpaperBackup(
            appSupportPath: appSupportPath,
            wallpapers: ["screen-b": laterWallpaperURL.path]
        )
    )

    let backupURL = fixture.store.appSupportURL.appendingPathComponent("wallpaper_backup.json")
    let legacyBackupURL = fixture.store.appSupportURL.appendingPathComponent("wallpaper_backup_original.json")
    let backupData = try Data(contentsOf: backupURL)
    let legacyData = try Data(contentsOf: legacyBackupURL)
    let backup = try #require(JSONSerialization.jsonObject(with: backupData) as? [String: String])
    let legacyBackup = try #require(JSONSerialization.jsonObject(with: legacyData) as? [String: String])

    #expect(backup["screen-a"] == nil)
    #expect(backup["screen-b"] == latestWallpaperURL.standardizedFileURL.path)
    #expect(legacyBackup == backup)
}

@Test func disablingLockScreenRestoresUserRouteAndKeepsDesktopPlayback() async throws {
    let fixture = try NativeRuntimeFixture("disable-lock-restores-user")
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(ControlConfig(video_path: fixture.videoURL.path, playback_speed: 1))
    let agent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)
    let installer = RecordingLockScreenSaverInstaller()
    try installer.install(videoURL: fixture.videoURL)
    var enabledDuringUninstall: Bool?
    installer.onUninstall = { enabledDuringUninstall = fixture.store.loadConfig().show_on_lock_screen }
    installer.runtimeAliveProbe = { agent.isRunning }
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL,
                                                  lockScreenSaverInstaller: installer)
    let disabled = try await controller.setShowOnLockScreen(false)
    #expect(enabledDuringUninstall == false)
    #expect(disabled.config.show_on_lock_screen == false)
    #expect(disabled.config.video_path == fixture.videoURL.path)
    #expect(agent.isRunning)
    #expect(disabled.running)
    #expect(installer.runtimeAliveDuringUninstall == true)
    #expect(installer.preservingUninstallCallCount == 1)
    #expect(installer.playbackPauseCount == 0)
    #expect(!installer.isInstalled)
    #expect(fixture.store.loadCommand()?.config?.show_on_lock_screen == false)
}

@Test func disablingLockScreenStopsOnlyDedicatedAgentAndRemembersSelection() async throws {
    let fixture = try NativeRuntimeFixture("disable-lock-only-remembers-selection")
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(ControlConfig(video_path: "", playback_speed: 1))
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    let agent = try launchReadyTestAgent()
    defer { terminateAndReapTestAgent(agent) }
    try fixture.store.savePID(agent.processIdentifier)
    fixture.store.markLockScreenOnlyAgent(true)
    let installer = RecordingLockScreenSaverInstaller()
    try await installer.installLockScreenOnly(videoURL: fixture.videoURL)
    installer.runtimeAliveProbe = { fixture.store.processIsAlive(pid: Int(agent.processIdentifier)) }
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL,
                                                  lockScreenSaverInstaller: installer)
    let disabled = try await controller.setShowOnLockScreen(false)
    #expect(disabled.config.show_on_lock_screen == false)
    #expect(disabled.lock_screen_only == false)
    #expect(!fixture.store.isLockScreenOnlyAgent())
    #expect(fixture.store.loadPID() == nil)
    #expect(installer.runtimeAliveDuringUninstall == false)
    #expect(installer.playbackPauseCount == 0)
    #expect(fixture.store.loadLockScreenOnlySource() == fixture.videoURL.standardizedFileURL)
    #expect(fixture.store.loadCommand() == nil)
    #expect(!installer.isInstalled)
}

@Test(arguments: [false, true])
func reenablingLockScreenAfterDisableReusesSelection(secure: Bool) async throws {
    let fixture = try NativeRuntimeFixture("reenable-legacy-lock-selection")
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(ControlConfig(video_path: "", playback_speed: 1))
    try fixture.store.saveLockScreenOnlySource(fixture.videoURL)
    let installer = RecordingLockScreenSaverInstaller()
    installer.supportsSecureLockScreen = secure
    try await installer.installLockScreenOnly(videoURL: fixture.videoURL)
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL,
                                                  lockScreenSaverInstaller: installer)
    _ = try await controller.setShowOnLockScreen(false)
    let enabled = try await controller.setShowOnLockScreen(true)
    #expect(enabled.config.show_on_lock_screen == true)
    #expect(enabled.lock_screen_only == true)
    #expect(installer.installedLockScreenOnlyVideoURL == fixture.videoURL)
    #expect(fixture.store.loadLockScreenOnlySource() == fixture.videoURL.standardizedFileURL)
}

@Test func reenablingRunningWallpaperExplicitlyRearmsLockScreen() async throws {
    let fixture = try NativeRuntimeFixture("reenable-running-wallpaper")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer
    )
    _ = try await controller.start(videoURL: fixture.videoURL, speed: 1.25)
    let pid = try #require(fixture.store.loadPID())
    for _ in 0..<2 {
        _ = try await controller.setShowOnLockScreen(false)
        #expect(fixture.store.loadCommand()?.action == .update)
        #expect(!installer.isInstalled)
        fixture.store.markLockScreenAgentReady(true)
        _ = try await controller.setShowOnLockScreen(true)
        #expect(fixture.store.loadCommand()?.action == .rearmLockScreen)
        #expect(!fixture.store.isLockScreenAgentReady())
        #expect(installer.installedVideoURL == fixture.videoURL)
        #expect(fixture.store.loadPID() == pid)
        #expect(fixture.store.loadConfig().video_path == fixture.videoURL.path)
        #expect(fixture.store.loadConfig().playback_speed == 1.25)
        #expect(fixture.store.isPaused() == false)
    }
    // An unrelated config update may have already persisted ON. The user's
    // explicit enable must still repair the source without reloading Desktop.
    _ = try await controller.setShowOnLockScreen(true)
    #expect(fixture.store.loadCommand()?.action == .rearmLockScreen)
    #expect(fixture.store.loadPID() == pid)
}

@Test func enablingLockScreenWithoutDesktopStartsDedicatedRuntime() async throws {
    let fixture = try NativeRuntimeFixture("enable-without-desktop")
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(ControlConfig(video_path: fixture.videoURL.path, playback_speed: 1, show_on_lock_screen: false))
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL,
                                                   lockScreenSaverInstaller: installer)
    _ = try await controller.setShowOnLockScreen(true)
    #expect(fixture.store.processIsAlive(pid: fixture.store.loadPID()))
    #expect(fixture.store.isLockScreenOnlyAgent())
    #expect(installer.installedLockScreenOnlyVideoURL == fixture.videoURL)
    #expect(installer.desktopAgentInstallCallCount == 0)
    _ = try await controller.setShowOnLockScreen(false)
    #expect(!fixture.store.processIsAlive(pid: fixture.store.loadPID()))
    _ = try await controller.setShowOnLockScreen(true)
    #expect(fixture.store.processIsAlive(pid: fixture.store.loadPID()))
    #expect(fixture.store.isLockScreenOnlyAgent())
}

@Test func lockScreenCheckboxRoutesToRunningTerminalInsteadOfSavedVideo() async throws {
    let fixture = try NativeRuntimeFixture("terminal-lock-checkbox")
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(ControlConfig(video_path: fixture.videoURL.path, playback_speed: 1, show_on_lock_screen: true))
    let installer = RecordingLockScreenSaverInstaller()
    var transitions: [Bool] = []
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer, terminalRuntimeIsRunning: { true },
        terminalLockScreenToggle: { enabled in
            #expect(fixture.store.loadConfig().show_on_lock_screen == enabled)
            transitions.append(enabled)
        })
    _ = try await controller.setShowOnLockScreen(false)
    _ = try await controller.setShowOnLockScreen(true)
    #expect(transitions == [false, true])
    #expect(installer.desktopAgentInstallCallCount == 0)
    #expect(installer.installedLockScreenOnlyVideoURL == nil)
    #expect(installer.preservingUninstallCallCount == 0)
    #expect(fixture.store.loadPID() == nil)
}

@Test func lockScreenCheckboxRestoresFlagWhenTerminalCannotPrepareFrame() async throws {
    let fixture = try NativeRuntimeFixture("terminal-lock-checkbox-failure")
    defer { fixture.cleanup() }
    try fixture.store.saveConfig(ControlConfig(video_path: fixture.videoURL.path, playback_speed: 1, show_on_lock_screen: false))
    var transitions: [Bool] = []
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller(), terminalRuntimeIsRunning: { true },
        terminalLockScreenToggle: { enabled in
            transitions.append(enabled)
            if enabled { throw TerminalWallpaperControllerError.lockScreenFrameNotReady }
        })
    await #expect(throws: TerminalWallpaperControllerError.lockScreenFrameNotReady) {
        _ = try await controller.setShowOnLockScreen(true)
    }
    #expect(fixture.store.loadConfig().show_on_lock_screen == false)
    #expect(transitions == [true, false])
}

/// A Mac whose every downloaded Aerial is in use, or that has none: the
/// native route has no slot to carry the Lock Screen video.
private final class SlotlessModernInstaller: ModernLockScreenInstalling {
    let isAvailable = true
    var isInstalled = false
    var hasFreeAerialSlot = false
    private(set) var attempts = 0

    private func claimSlot() throws {
        attempts += 1
        guard hasFreeAerialSlot else {
            throw AerialLockScreenInstallerError.aerialAssetUnavailable
        }
        isInstalled = true
    }

    func install(videoURL: URL) throws { try claimSlot() }
    func installForDesktopAgent(
        videoURL: URL, playbackSpeed: Double, scaleMode: WallpaperScaleMode
    ) async throws { try claimSlot() }
    func installLockScreenOnly(videoURL: URL) throws { try claimSlot() }
    func installLockScreenOnly(
        videoURL: URL, playbackSpeed: Double, scaleMode: WallpaperScaleMode
    ) async throws { try claimSlot() }
    func uninstall() throws { isInstalled = false }
    func lockScreenOnlyStatus(videoURL: URL?) -> LockScreenOnlyGenerationStatus {
        LockScreenOnlyGenerationStatus(
            installed: isInstalled, sourceMatches: isInstalled,
            assetValid: isInstalled, providerAvailable: isInstalled,
            providerRunning: isInstalled, wallpaperStoreValid: isInstalled,
            screenSaverSelected: isInstalled
        )
    }
    func repairLockScreenOnlyGeneration(
        videoURL: URL, shouldProceed: @escaping () -> Bool
    ) throws -> Bool { false }
}

/// The bundled screen saver: it can be removed and installed again.
private final class ScreenSaverRecorder: LockScreenSaverInstalling {
    private(set) var installedVideoURL: URL?
    var isInstalled: Bool { installedVideoURL != nil }

    func install(videoURL: URL) throws { installedVideoURL = videoURL }
    func installLockScreenOnly(videoURL: URL) throws { installedVideoURL = videoURL }
    func uninstall() throws { installedVideoURL = nil }
    func uninstallLockScreenOnlyPreservingCurrentDesktop() throws { installedVideoURL = nil }
    func lockScreenOnlyStatus(videoURL: URL?) -> LockScreenOnlyGenerationStatus {
        LockScreenOnlyGenerationStatus(
            installed: isInstalled, sourceMatches: isInstalled,
            assetValid: isInstalled, providerAvailable: isInstalled,
            providerRunning: isInstalled, wallpaperStoreValid: isInstalled,
            screenSaverSelected: isInstalled
        )
    }
    func repairLockScreenOnlyGeneration(
        videoURL: URL, shouldProceed: @escaping () -> Bool
    ) throws -> Bool { false }
}

private func slotlessController(
    _ fixture: NativeRuntimeFixture
) throws -> (NativeWallpaperController, SlotlessModernInstaller, ScreenSaverRecorder) {
    let modern = SlotlessModernInstaller()
    let legacy = ScreenSaverRecorder()
    let adapter = WallpaperPlatformAdapter(
        modern: ModernMacOS26Adapter(
            installer: modern,
            operatingSystemVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)
        ),
        legacy: LegacyMacOSAdapter(installer: legacy)
    )
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: adapter,
        nativeBridgeCapabilitiesOverride: .init(availability: .available)
    )
    return (controller, modern, legacy)
}

@Test func startWithoutAFreeAerialSlotKeepsTheDesktopAndUsesTheScreenSaver() async throws {
    let fixture = try NativeRuntimeFixture("slotless-start")
    defer { fixture.cleanup() }
    let (controller, modern, legacy) = try slotlessController(fixture)
    #expect(controller.lockScreenCapabilities.supportsSecureLockScreen)

    let status = try await controller.start(videoURL: fixture.videoURL, speed: 1)

    #expect(fixture.store.processIsAlive(pid: status.pid), "The Desktop wallpaper must keep playing")
    #expect(fixture.store.loadConfig().video_path == fixture.videoURL.path)
    #expect(legacy.installedVideoURL == fixture.videoURL, "The screen saver carries the Lock Screen")
    #expect(!modern.isInstalled)
    #expect(!controller.lockScreenCapabilities.supportsSecureLockScreen)
    let notice = try #require(controller.lockScreenNotice)
    #expect(notice.contains("no downloaded Aerial wallpaper"))
    #expect(notice.contains("System Settings > Wallpaper"), "The notice must say what to do next")
    #expect(!notice.contains("bridge"), "Internal runtime labels stay in the log")
    _ = try await controller.clearWallpaper()
}

@Test func downloadingAnAerialLetsTheNextStartUseTheNativeLockScreen() async throws {
    let fixture = try NativeRuntimeFixture("slotless-retry")
    defer { fixture.cleanup() }
    let (controller, modern, _) = try slotlessController(fixture)
    _ = try await controller.start(videoURL: fixture.videoURL, speed: 1)
    #expect(controller.lockScreenNotice != nil)

    // Status refreshes keep the fallback; only an explicit Start retries.
    try await controller.syncLockScreenSaver()
    let attemptsBeforeRetry = modern.attempts
    #expect(controller.lockScreenNotice != nil)

    modern.hasFreeAerialSlot = true
    _ = try await controller.start(videoURL: fixture.videoURL, speed: 1)

    #expect(modern.attempts == attemptsBeforeRetry + 1)
    #expect(modern.isInstalled)
    #expect(controller.lockScreenCapabilities.supportsSecureLockScreen)
    #expect(controller.lockScreenNotice == nil)
    _ = try await controller.clearWallpaper()
}

@Test func lockScreenOnlyWithoutAFreeAerialSlotUsesTheScreenSaverWithoutAnAgent() async throws {
    let fixture = try NativeRuntimeFixture("slotless-lock-only")
    defer { fixture.cleanup() }
    let (controller, modern, legacy) = try slotlessController(fixture)

    _ = try await controller.installLockScreenVideo(fixture.videoURL, placement: .alone)

    #expect(!modern.isInstalled)
    #expect(legacy.installedVideoURL != nil)
    #expect(!fixture.store.isLockScreenOnlyAgent())
    #expect(fixture.store.loadPID() == nil, "The screen saver needs no dedicated agent")
    #expect(controller.lockScreenNotice?.contains("System Settings > Wallpaper") == true)
}

@Test(arguments: [
    ("lock-screen-rearm-failed: macOS did not restart the Lock Screen wallpaper provider.",
     "macOS did not switch the Lock Screen to this wallpaper. macOS did not restart"),
    ("native-lock-bridge-not-ready", "Lock Screen helper did not respond"),
    ("native-lock-bridge-unavailable: Bridge exited", "Lock Screen helper stopped responding. Bridge exited."),
    ("desktop-store-restoration-failed: store busy", "did not finish restoring the Desktop wallpaper settings"),
])
func lockScreenReadinessFailuresNameTheCauseAndTheNextStep(reason: String, cause: String) {
    let message = NativeWallpaperController.sharedLockScreenReadinessFailure(
        healthReason: reason, timeout: 15)
    #expect(message.contains(cause))
    #expect(message.contains("Set the wallpaper again to retry"))
    #expect(!message.contains(reason.split(separator: ":")[0]), "The raw health label stays in the log")
}

@Test func lockScreenReadinessTimeoutExplainsWhatToCheck() {
    let message = NativeWallpaperController.sharedLockScreenReadinessFailure(
        healthReason: nil, timeout: 15)
    #expect(message.contains("after 15 seconds"))
    #expect(message.contains("goes away once it is ready"))
    #expect(!message.contains("Set Wallpaper"), "The main window has no Set Wallpaper button")
    #expect(NativeWallpaperController.sharedLockScreenFailureIsFinal("native-lock-bridge-not-ready"))
    #expect(NativeWallpaperController.sharedLockScreenFailureIsFinal("lock-screen-rearm-failed: x"))
    #expect(!NativeWallpaperController.sharedLockScreenFailureIsFinal("native-lock-bridge-ready"))
    #expect(!NativeWallpaperController.sharedLockScreenFailureIsFinal("desktop-store-restoration-failed: x"))
}

@Test func aDesktopVideoLeavesTheLockScreenToATerminalAndTakesItBack() async throws {
    let fixture = try NativeRuntimeFixture("lock-release-terminal")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL, lockScreenSaverInstaller: installer
    )
    let lockVideo = fixture.root.appendingPathComponent("lock-only.mp4")
    try FileManager.default.copyItem(at: fixture.videoURL, to: lockVideo)
    let started = try await controller.start(videoURL: fixture.videoURL, speed: nil)
    let desktopPID = try #require(started.pid)
    _ = try await controller.installLockScreenVideo(lockVideo, placement: .besideDesktop)

    let released = try await controller.releaseLockScreenToTerminal()
    // The Desktop video keeps playing; the terminal now owns the Lock Screen
    // and the agent no longer presents there.
    #expect(released.running && released.pid == desktopPID && fixture.store.processIsAlive(pid: desktopPID))
    #expect(fixture.store.loadLockScreenOwner() == .terminal)
    #expect(fixture.store.loadDesktopLockScreenSource() == nil && released.lock_screen_source == nil)
    #expect(installer.preservingUninstallCallCount == 1)
    #expect(fixture.store.loadCommand()?.action == .update)
    let agentConfig = fixture.store.agentConfig(fixture.store.loadConfig())
    #expect(agentConfig.show_on_lock_screen == false)
    // The user's own Lock Screen preference is unchanged.
    #expect(fixture.store.loadConfig().show_on_lock_screen != false)

    _ = try await controller.reclaimLockScreen()
    #expect(fixture.store.loadLockScreenOwner() == nil)
    #expect(installer.installedVideoURL == fixture.videoURL)
}

/// A Desktop video started beside a Terminal animation that keeps the Lock
/// Screen: the agent never presents there and Start does not wait for a
/// Lock Screen it will not show; the user's preference is unchanged.
@Test func aDesktopVideoStartedBesideALockScreenTerminalLeavesItTheLockScreen() async throws {
    let fixture = try NativeRuntimeFixture("start-beside-lock-terminal")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer,
        terminalRuntimeIsRunning: { true },
        terminalLockScreenToggle: { _ in Issue.record("The animation keeps the Lock Screen") }
    )
    try controller.keepLockScreenWithTerminal()
    let started = try await controller.start(videoURL: fixture.videoURL, speed: nil)
    #expect(started.running)
    #expect(fixture.store.loadLockScreenOwner() == .terminal)
    #expect(fixture.store.agentConfig(fixture.store.loadConfig()).show_on_lock_screen == false)
    #expect(fixture.store.loadConfig().show_on_lock_screen != false)
    #expect(fixture.store.loadCommand()?.action != .rearmLockScreen)
    #expect(installer.desktopAgentInstallCallCount == 0)
    _ = try await controller.clearWallpaper()
    #expect(fixture.store.loadLockScreenOwner() == .terminal)
    #expect(installer.uninstallCallCount == 0)
}

@Test func aLockScreenVideoBesideATerminalDesktopTakesTheTerminalOffTheLockScreen() async throws {
    let fixture = try NativeRuntimeFixture("lock-beside-terminal")
    defer { fixture.cleanup() }
    var terminalLock: [Bool] = []
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller(),
        terminalRuntimeIsRunning: { true },
        terminalLockScreenToggle: { terminalLock.append($0) }
    )
    let status = try await controller.installLockScreenVideo(fixture.videoURL, placement: .alone)
    #expect(status.lock_screen_only == true)
    #expect(terminalLock == [false])
    #expect(fixture.store.loadLockScreenOwner() == .video)
    let terminalStore = TerminalWallpaperRuntimeStore(
        appSupportURL: fixture.store.appSupportURL.appendingPathComponent("terminal-wallpaper"))
    #expect(terminalStore.lockScreenOwner == "video" && !terminalStore.lockScreenPlaybackEnabled)

    // Remove gives the Lock Screen back to the terminal on the Desktop.
    _ = try await controller.clearWallpaper()
    #expect(terminalLock == [false, true])
    #expect(fixture.store.loadLockScreenOwner() == nil)
}

@Test func aFailedLockScreenVideoBesideATerminalGivesTheTerminalTheLockScreenBack() async throws {
    let fixture = try NativeRuntimeFixture("lock-beside-terminal-fail")
    defer { fixture.cleanup() }
    var terminalLock: [Bool] = []
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller(),
        terminalRuntimeIsRunning: { true },
        terminalLockScreenToggle: { terminalLock.append($0) }
    )
    let missing = fixture.root.appendingPathComponent("missing.mp4")
    await #expect(throws: (any Error).self) {
        _ = try await controller.installLockScreenVideo(missing, placement: .alone)
    }
    #expect(fixture.store.loadLockScreenOwner() == nil)
    #expect(terminalLock.isEmpty || terminalLock == [false, true])
}

@Test func startFromLockScreenOnlyPutsBackTheUsersDesktopBeforeAndAfterAFailure() async throws {
    let fixture = try NativeRuntimeFixture("desktop-guard-start")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    var captures = 0, restores = 0
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL, lockScreenSaverInstaller: installer,
        captureDesktopDescriptors: { captures += 1; return { restores += 1; return true } }
    )
    _ = try await controller.installLockScreenVideo(fixture.videoURL, placement: .alone)
    // Lock Screen only checks the Desktop afterwards, whatever happened.
    #expect(captures == 1 && restores == 1)

    installer.failNextDesktopInstall = true
    await #expect(throws: (any Error).self) {
        _ = try await controller.start(videoURL: fixture.videoURL, speed: nil)
    }
    // Once before the shared route backs up the Desktop, once after the
    // failure: the user's Desktop is never left as the system placeholder.
    #expect(captures == 2 && restores == 3)
    #expect(fixture.store.isLockScreenOnlyMode(), "The Lock Screen keeps playing")

    // Remove of the Lock Screen only route keeps the Desktop too.
    _ = try await controller.clearWallpaper()
    #expect(captures == 3 && restores == 4)
}

@Test func startFromADesktopVideoDoesNotTouchTheDesktopGuard() async throws {
    let fixture = try NativeRuntimeFixture("desktop-guard-shared")
    defer { fixture.cleanup() }
    var restores = 0
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller(),
        captureDesktopDescriptors: { { restores += 1; return false } }
    )
    _ = try await controller.start(videoURL: fixture.videoURL, speed: nil)
    _ = try await controller.start(videoURL: fixture.videoURL, speed: nil)
    // Only a failure, or leaving Lock Screen only, needs the check.
    #expect(restores == 0)
}

/// Lets a background callback read and write the runtime files of a test
/// store. The store's own state is immutable after init; every call goes to
/// files and launchctl, which the agent also uses across processes.
private struct RuntimeStoreAccess: @unchecked Sendable {
    let store: WallpaperRuntimeStore
    init(_ store: WallpaperRuntimeStore) { self.store = store }
    var agentIsAlive: Bool { store.processIsAlive(pid: store.loadPID()) }
}

// AuraFlow 1.3.6 (19) from a GitHub download: the first Start after
// installing failed with "The wallpaper agent stopped before Lock Screen was
// ready". launchd had started the agent, but Gatekeeper's first-launch scan
// delayed it, so its PID was not recorded yet when Start checked for it.
private final class DelayedLoginAgent: @unchecked Sendable {
    private let lock = NSLock()
    private var launched = false
    var pid: Int32?

    /// Starts `helper` after `delay` and records its PID as the agent does,
    /// or writes the agent's exit health when `exitReason` is given.
    func launch(helper: URL, store: WallpaperRuntimeStore, delay: TimeInterval, exitReason: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard !launched else { return }
        launched = true
        let storeAccess = RuntimeStoreAccess(store)
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
            let store = storeAccess.store
            if let exitReason {
                try? store.saveHealth(DaemonHealth(reason: exitReason, updated_at: Date().timeIntervalSince1970))
                return
            }
            let process = Process()
            process.executableURL = helper
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return }
            self.lock.lock(); self.pid = process.processIdentifier; self.lock.unlock()
            try? store.savePID(process.processIdentifier)
        }
    }
}

private func delayedLoginAgentStore(root: URL, agent: DelayedLoginAgent, helper: URL, delay: TimeInterval,
                                    exitReason: String? = nil) -> WallpaperRuntimeStore {
    var store: WallpaperRuntimeStore!
    store = WallpaperRuntimeStore(
        appSupportURL: root.appendingPathComponent("Support", isDirectory: true),
        launchAgentURL: root.appendingPathComponent("LaunchAgents/com.andrijvergeles.auraflow.plist"),
        launchctlRunner: { arguments in
            if arguments.first == "bootstrap" || arguments.first == "kickstart" {
                agent.launch(helper: helper, store: store, delay: delay, exitReason: exitReason)
            }
            return LaunchctlResult(succeeded: true)
        }
    )
    return store
}

@Test func startWaitsForALoginAgentWhoseFirstLaunchIsDelayed() async throws {
    let fixture = try NativeRuntimeFixture("delayed-login-agent")
    defer { fixture.cleanup() }
    let agent = DelayedLoginAgent()
    let store = delayedLoginAgentStore(root: fixture.root, agent: agent, helper: fixture.helperURL, delay: 0.8)
    defer {
        _ = store.terminateDaemon(timeout: 0.2)
        if let pid = agent.pid { reapTestChild(Int(pid)) }
    }
    try store.ensureDirectories()
    var config = store.loadConfig()
    config.autostart = true
    config.show_on_lock_screen = false
    try store.saveConfig(config)
    let controller = try NativeWallpaperController(
        store: store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller(), agentLaunchTimeout: 10)

    let status = try await controller.start(videoURL: fixture.videoURL, speed: 1)

    let pid = try #require(agent.pid)
    #expect(status.running)
    #expect(status.pid == Int(pid))
    #expect(store.loadCommand()?.action == .reload)
}

@Test func startReportsALoginAgentThatExitsWhileStartingWithoutWaitingForTheTimeout() async throws {
    let fixture = try NativeRuntimeFixture("exiting-login-agent")
    defer { fixture.cleanup() }
    let agent = DelayedLoginAgent()
    let store = delayedLoginAgentStore(root: fixture.root, agent: agent, helper: fixture.helperURL, delay: 0.3,
                                       exitReason: "runtime-identity-persistence-failed")
    try store.ensureDirectories()
    var config = store.loadConfig()
    config.autostart = true
    config.show_on_lock_screen = false
    try store.saveConfig(config)
    let controller = try NativeWallpaperController(
        store: store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller(), agentLaunchTimeout: 30)

    let started = Date()
    do {
        _ = try await controller.start(videoURL: fixture.videoURL, speed: 1)
        Issue.record("Start must fail when the agent exits while starting")
    } catch {
        #expect(error.localizedDescription.contains("save its startup information"))
        #expect(!error.localizedDescription.contains("runtime-identity-persistence-failed"))
    }
    #expect(Date().timeIntervalSince(started) < 10)
}

/// `String(cString:)` on an array is deprecated: read up to the terminator.
private func stringFromNullTerminated(_ buffer: [CChar]) -> String {
    String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// A new Desktop video while the Lock Screen keeps its own video: the
/// separate Lock Screen source is in place before the agent starts and the
/// Lock Screen route is installed with that video, never the Desktop's.
/// A plain Start afterwards plays one video on both places again, and a
/// failed Start keeps the Lock Screen-only route.
@Test func aDesktopVideoStartedKeepingTheLockScreenVideoNeverInstallsItThere() async throws {
    let fixture = try NativeRuntimeFixture("start-keeping-lock-video")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL, lockScreenSaverInstaller: installer)
    let lockURL = fixture.root.appendingPathComponent("lock.png")
    try FileManager.default.copyItem(at: fixture.videoURL, to: lockURL)
    _ = try await controller.installLockScreenVideo(lockURL, placement: .alone)

    installer.failNextDesktopInstall = true
    await #expect(throws: (any Error).self) {
        _ = try await controller.start(videoURL: fixture.videoURL, speed: nil, lockScreen: .keep(lockURL))
    }
    #expect(fixture.store.isLockScreenOnlyMode(), "A failed Start keeps the Lock Screen video playing")
    #expect(fixture.store.loadDesktopLockScreenSource() == nil)

    var sourceWhenTheRouteInstalls: URL?
    installer.onInstallForDesktopAgent = { sourceWhenTheRouteInstalls = fixture.store.loadDesktopLockScreenSource() }
    let status = try await controller.start(videoURL: fixture.videoURL, speed: nil, lockScreen: .keep(lockURL))
    #expect(status.running)
    #expect(installer.installedVideoURL?.standardizedFileURL == lockURL.standardizedFileURL)
    #expect(sourceWhenTheRouteInstalls == lockURL.standardizedFileURL)
    #expect(fixture.store.loadDesktopLockScreenSource() == lockURL.standardizedFileURL)
    #expect(fixture.store.loadLockScreenOnlySource() == nil && !fixture.store.isLockScreenOnlyMode())
    #expect(fixture.store.loadConfig().video_path == fixture.videoURL.standardizedFileURL.path)

    _ = try await controller.start(videoURL: fixture.videoURL, speed: nil)
    #expect(fixture.store.loadDesktopLockScreenSource() == nil)
    #expect(installer.installedVideoURL?.standardizedFileURL == fixture.videoURL.standardizedFileURL)

    // The Desktop's own video as the kept one is simply one video on both.
    _ = try await controller.start(videoURL: fixture.videoURL, speed: nil, lockScreen: .keep(fixture.videoURL))
    #expect(fixture.store.loadDesktopLockScreenSource() == nil)
}

/// × on the Desktop while another video plays beside it on the Lock Screen:
/// that Lock Screen video moves to the Lock Screen alone. It used to be
/// taken for a new video beside the Desktop, so nothing changed and the
/// main window waited until it gave up.
@Test func theVideoBesideTheDesktopMovesToTheLockScreenAlone() async throws {
    let fixture = try NativeRuntimeFixture("beside-video-moves-lock-only")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(
        store: fixture.store, helperURL: fixture.helperURL, lockScreenSaverInstaller: installer)
    let lockURL = fixture.root.appendingPathComponent("lock.png")
    try FileManager.default.copyItem(at: fixture.videoURL, to: lockURL)
    _ = try await controller.start(videoURL: fixture.videoURL, speed: nil)
    _ = try await controller.installLockScreenVideo(lockURL, placement: .besideDesktop)
    #expect(fixture.store.loadDesktopLockScreenSource() == lockURL.standardizedFileURL)
    #expect(!fixture.store.isLockScreenOnlyMode(), "Another video goes beside the Desktop")

    let status = try await controller.installLockScreenVideo(lockURL, placement: .alone)
    #expect(status.lock_screen_only == true && !status.running)
    #expect(fixture.store.isLockScreenOnlyMode())
    #expect(fixture.store.loadLockScreenOnlySource() == lockURL.standardizedFileURL)
    #expect(fixture.store.loadDesktopLockScreenSource() == nil)
    #expect(installer.installedVideoURL?.standardizedFileURL == lockURL.standardizedFileURL)
}

/// Exercise the buttons through the real lifecycle queue, persisted store
/// and controller. Only the system installer and agent are test doubles.
@Test @MainActor
func independentVideoButtonsPreserveTheOtherRouteAndDesktopProcess() async throws {
    let fixture = try NativeRuntimeFixture("independent-buttons")
    defer { fixture.cleanup() }
    let store = fixture.store
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(store: store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer, systemWallpaperHandoff: { {} })
    let model = AppViewModel(controller: controller, catalogProvider: MockCatalogProvider(wallpapers: []),
        appSupportDirectoryURL: store.appSupportURL)
    let desktop = fixture.videoURL.standardizedFileURL
    let lock = fixture.root.appendingPathComponent("lock.png").standardizedFileURL
    let next = fixture.root.appendingPathComponent("next.png").standardizedFileURL
    for url in [lock, next] { try FileManager.default.copyItem(at: desktop, to: url) }

    func check(_ desk: URL?, _ screen: URL?) async throws {
        await model.replacementTask?.value
        try #require(model.alertMessage == nil, "\(model.alertMessage ?? "")")
        let expected = WallpaperArrangement(desktop: desk.map(PlacedWallpaper.video),
                                            lockScreen: screen.map(PlacedWallpaper.video))
        #expect(model.currentArrangement == expected)
        model.apply(status: try controller.status(), refreshPreview: false)
        #expect(model.currentArrangement == expected)
    }

    model.previewVideo(desktop)
    model.place(.desktop)
    try await check(desktop, nil)
    #expect(installer.desktopAgentInstallCallCount == 0)
    #expect(installer.uninstallCallCount == 0)
    #expect(store.loadConfig().show_on_lock_screen == false)
    let pid = try #require(store.loadPID())

    model.previewVideo(lock)
    model.place(.lockScreen)
    try await check(desktop, lock)
    #expect(installer.desktopAgentInstallCallCount == 1)
    #expect(installer.installedVideoURL == lock)
    #expect(store.loadPID() == pid)
    let off = try await controller.setShowOnLockScreen(false)
    model.apply(status: off, refreshPreview: false)
    try await check(desktop, nil)
    #expect(store.loadDesktopLockScreenSource() == lock)
    let on = try await controller.setShowOnLockScreen(true)
    model.apply(status: on, refreshPreview: false)
    try await check(desktop, lock)
    #expect(installer.installedVideoURL == lock)
    let installsBeforeClear = installer.desktopAgentInstallCallCount

    for enabled in [true, false] {
        let command = store.loadCommand()?.id
        let frame = try Data(contentsOf: store.lastFrameURL)
        _ = try controller.setAutostart(enabled)
        #expect(store.loadCommand()?.id == command)
        #expect(try Data(contentsOf: store.lastFrameURL) == frame)
        #expect(store.loadDesktopLockScreenSource() == lock)
        #expect(store.loadConfig().show_on_lock_screen == true)
    }

    model.previewVideo(next)
    model.clear(.lockScreen)
    try await check(desktop, nil)
    #expect(store.loadDesktopLockScreenSource() == nil)
    #expect(installer.desktopAgentInstallCallCount == installsBeforeClear)
    #expect(store.loadPID() == pid)
    #expect(store.loadCommand()?.action == .update)
    model.place(.lockScreen)
    try await check(desktop, next)
    model.previewVideo(desktop)
    model.place(.both)
    try await check(desktop, desktop)
    #expect(store.loadPID() == pid)
    #expect(store.loadCommand()?.action == .rearmLockScreen)

    model.previewVideo(lock)
    model.place(.lockScreen)
    try await check(desktop, lock)
    model.previewVideo(next)
    model.clear(.desktop)
    try await check(nil, lock)
    #expect(store.loadLockScreenOnlySource() == lock)
    #expect(store.loadConfig().video_path.isEmpty)
    #expect(installer.installedLockScreenOnlyVideoURL == lock)
    model.place(.desktop)
    try await check(next, lock)
    #expect(store.loadDesktopLockScreenSource() == lock)
    model.previewVideo(desktop)
    model.place(.both)
    try await check(desktop, desktop)
    #expect(store.loadDesktopLockScreenSource() == nil)
    #expect(store.loadLockScreenOnlySource() == nil)
}

@Test func failedVideoPlacementRestoresTheSeparateLockScreenRoute() async throws {
    let fixture = try NativeRuntimeFixture("split-failure")
    defer { fixture.cleanup() }
    let installer = RecordingLockScreenSaverInstaller()
    let controller = try NativeWallpaperController(store: fixture.store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: installer, systemWallpaperHandoff: { {} })
    let lock = fixture.root.appendingPathComponent("lock.png").standardizedFileURL
    try FileManager.default.copyItem(at: fixture.videoURL, to: lock)
    let desktop = try await controller.start(videoURL: fixture.videoURL, speed: nil, lockScreen: .off)
    for enabled in [true, false] {
        let command = fixture.store.loadCommand()?.id
        _ = try controller.setAutostart(enabled)
        #expect(fixture.store.loadCommand()?.id == command)
        #expect(fixture.store.loadConfig().show_on_lock_screen == false)
        #expect(installer.desktopAgentInstallCallCount == 0)
    }
    _ = try await controller.installLockScreenVideo(lock, placement: .besideDesktop)
    _ = try await controller.installLockScreenVideo(lock, placement: .besideDesktop)
    #expect(fixture.store.loadPID() == desktop.pid)
    let recovered = try await controller.start(videoURL: nil, speed: nil)
    #expect(recovered.lock_screen_source == lock.path)
    #expect(installer.installedVideoURL == lock)
    installer.failNextDesktopInstall = true
    await #expect(throws: (any Error).self) {
        _ = try await controller.start(videoURL: fixture.videoURL, speed: nil, lockScreen: .sameVideo)
    }
    #expect(installer.installedVideoURL == lock)
    #expect(fixture.store.loadDesktopLockScreenSource() == lock)
    installer.uninstallError = .uninstallFailed
    await #expect(throws: (any Error).self) { _ = try await controller.clearLockScreenVideo() }
    #expect(fixture.store.loadDesktopLockScreenSource() == lock)
    #expect(fixture.store.loadConfig().show_on_lock_screen == true)
    #expect(fixture.store.loadPID() == desktop.pid)
}

/// Both running and waiting launchd jobs retain the old helper's launch
/// constraint. A kickstart of either one used to fail before the PID handshake.
@Test(arguments: [true, false], [true, false])
func helperUpdateReloadsTheLoginJobBeforeTheFirstPlacement(running: Bool, lockOnly: Bool) throws {
    let fixture = try NativeRuntimeFixture("upgrade-login")
    defer { fixture.cleanup() }
    let old = Process()
    old.executableURL = fixture.helperURL
    if running {
        try old.run()
        try fixture.store.savePID(old.processIdentifier)
    }
    defer { if old.isRunning { old.terminate() }; if running { old.waitUntilExit() } }
    let agent = DelayedLoginAgent()
    var calls: [String] = []
    var store: WallpaperRuntimeStore!
    store = WallpaperRuntimeStore(appSupportURL: fixture.store.appSupportURL,
        launchAgentURL: fixture.store.launchAgentURL, launchctlRunner: { arguments in
            let action = arguments.first ?? ""
            if action == "print" {
                return LaunchctlResult(succeeded: true,
                    output: running ? "state = running\npid = \(old.processIdentifier)" : "state = waiting")
            }
            calls.append(action)
            if action == "bootstrap" {
                agent.launch(helper: fixture.helperURL, store: store, delay: 0.05)
            }
            return LaunchctlResult(succeeded: true)
        })
    var config = store.loadConfig()
    config.autostart = true
    config.video_path = lockOnly ? "" : fixture.videoURL.path
    config.show_on_lock_screen = lockOnly
    try store.saveConfig(config)
    if lockOnly {
        try store.saveLockScreenOnlySource(fixture.videoURL)
        store.markLockScreenOnlyAgent(true)
    }
    let bridge = fixture.root.appendingPathComponent("mock-bridge")
    try store.registerLaunchAtLogin(helperPath: fixture.helperURL.path, nativeBridgePath: bridge.path)
    let before = try Data(contentsOf: store.launchAgentURL)
    _ = try NativeWallpaperController(store: store, helperURL: fixture.helperURL, helperChanged: true,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller(), nativeBridgeURL: bridge,
        nativeBridgeCapabilitiesOverride: .init(availability: .available), agentLaunchTimeout: 2)
    let deadline = Date().addingTimeInterval(2)
    while !store.daemonProcessStatus.isOwned && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
    #expect(calls == ["bootout", "bootstrap"])
    #expect(try Data(contentsOf: store.launchAgentURL) == before)
    #expect(store.daemonProcessStatus.isOwned)
    #expect(store.isLockScreenOnlyMode() == lockOnly)
    #expect(store.loadCommand() == nil)
    #expect(store.loadConfig().show_on_lock_screen == lockOnly)
}

@Test(arguments: [true, false])
func loginAgentRemovedByTheSystemRetriesOnceWithoutWaitingForTheTimeout(recovered: Bool) async throws {
    let fixture = try NativeRuntimeFixture("lost-login-job")
    defer { fixture.cleanup() }
    let agent = DelayedLoginAgent()
    var attempts = 0
    var store: WallpaperRuntimeStore!
    store = WallpaperRuntimeStore(appSupportURL: fixture.store.appSupportURL,
        launchAgentURL: fixture.store.launchAgentURL, launchctlRunner: { arguments in
            if arguments.first == "print" {
                let running = recovered && attempts >= 2
                return LaunchctlResult(succeeded: running, output: running ? "state = running" : "Could not find service")
            }
            if arguments.first == "bootstrap" {
                attempts += 1
                if recovered, attempts == 2 { agent.launch(helper: fixture.helperURL, store: store, delay: 0.05) }
            }
            return LaunchctlResult(succeeded: true)
        })
    var config = store.loadConfig()
    config.autostart = true
    config.show_on_lock_screen = false
    config.video_path = ""
    try store.saveConfig(config)
    let controller = try NativeWallpaperController(store: store, helperURL: fixture.helperURL,
        lockScreenSaverInstaller: RecordingLockScreenSaverInstaller(), agentLaunchTimeout: 5)
    let started = Date()
    do {
        let status = try await controller.start(videoURL: fixture.videoURL, speed: 1, lockScreen: .off)
        #expect(recovered && status.running)
    } catch {
        #expect(!recovered)
        #expect(error.localizedDescription.contains("twice during startup"))
    }
    #expect(Date().timeIntervalSince(started) < 4)
    #expect(attempts == 2)
}
