import Foundation
import Testing
@testable import WallpaperControlApp

private struct NoopTerminalWallpaperStore: TerminalScreenSaverStoreCoordinating {
    func activate() throws {}
    func restoreIfOwned() throws {}
}

private final class InMemoryScreenSaverPreferences: ScreenSaverPreferenceManaging {
    var selectedModule: ScreenSaverModulePreference?
    var idleTime: Int
    var acceptsChanges = true
    var ignoresChanges = false

    init(
        selectedModule: ScreenSaverModulePreference?,
        idleTime: Int
    ) {
        self.selectedModule = selectedModule
        self.idleTime = idleTime
    }

    func apply(
        module: ScreenSaverModulePreference?,
        idleTime: Int?
    ) -> Bool {
        guard acceptsChanges else { return false }
        guard !ignoresChanges else { return true }
        selectedModule = module
        if let idleTime {
            self.idleTime = idleTime
        }
        return true
    }
}

private struct ScreenSaverSelectionFixture {
    let root: URL
    let destinationURL: URL
    let backupURL: URL
    let previousModule: ScreenSaverModulePreference
    let preferences: InMemoryScreenSaverPreferences
    let coordinator: ScreenSaverSelectionCoordinator

    init(idleTime: Int = 0) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "AuraFlowScreenSaverSelection-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        destinationURL = root.appendingPathComponent(
            "AuraFlowLockScreen.saver",
            isDirectory: true
        )
        backupURL = root.appendingPathComponent("screen_saver_backup.json")
        previousModule = ScreenSaverModulePreference(
            moduleName: "Ventura",
            path: "/System/Library/ExtensionKit/Extensions/Ventura.appex",
            type: 0
        )
        preferences = InMemoryScreenSaverPreferences(
            selectedModule: previousModule,
            idleTime: idleTime
        )
        coordinator = ScreenSaverSelectionCoordinator(
            fileManager: .default,
            preferences: preferences,
            destinationURL: destinationURL,
            backupURL: backupURL
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}

@Test func screenSaverActivationSelectsAuraFlowAndPreservesDisabledTimeout() async throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }

    try fixture.coordinator.activate()

    #expect(fixture.preferences.selectedModule?.moduleName == "AuraFlowLockScreen")
    #expect(fixture.preferences.selectedModule?.pointsTo(fixture.destinationURL) == true)
    #expect(fixture.preferences.idleTime == 0)
    #expect(FileManager.default.fileExists(atPath: fixture.backupURL.path))
}

@Test func screenSaverDeactivationRestoresPreviousSettings() async throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }

    try fixture.coordinator.activate()
    try fixture.coordinator.restoreIfNeeded()

    #expect(fixture.preferences.selectedModule == fixture.previousModule)
    #expect(fixture.preferences.idleTime == 0)
    #expect(!FileManager.default.fileExists(atPath: fixture.backupURL.path))
}

@Test func terminalSaverRestoresOnlySelectionItChanged() throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }

    try fixture.coordinator.restoreIfOwned()
    #expect(fixture.preferences.selectedModule == fixture.previousModule)
    try fixture.coordinator.activate()
    try fixture.coordinator.restoreIfOwned()
    #expect(fixture.preferences.selectedModule == fixture.previousModule)
    #expect(!FileManager.default.fileExists(atPath: fixture.backupURL.path))
}

@Test func terminalSaverDoesNotReplaceAlreadySelectedAuraFlow() throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }
    fixture.preferences.selectedModule = .init(
        moduleName: "AuraFlowLockScreen",
        path: fixture.destinationURL.path,
        type: 0
    )

    try fixture.coordinator.activate()
    try fixture.coordinator.restoreIfOwned()
    #expect(fixture.preferences.selectedModule?.pointsTo(fixture.destinationURL) == true)
    #expect(!FileManager.default.fileExists(atPath: fixture.backupURL.path))
}

@Test func screenSaverRestoreWithoutBackupPreservesCurrentTimeout() async throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }

    try fixture.coordinator.activate()
    try FileManager.default.removeItem(at: fixture.backupURL)
    #expect(throws: LockScreenSaverInstallerError.self) { try fixture.coordinator.restoreIfNeeded() }

    #expect(fixture.preferences.selectedModule?.pointsTo(fixture.destinationURL) == true)
    #expect(fixture.preferences.idleTime == 0)
}

@Test func screenSaverActivationPreservesExistingPositiveTimeout() async throws {
    let fixture = try ScreenSaverSelectionFixture(idleTime: 900)
    defer { fixture.cleanup() }

    try fixture.coordinator.activate()

    #expect(fixture.preferences.idleTime == 900)
}

@Test func screenSaverActivationReportsRejectedPreferences() async throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }
    fixture.preferences.acceptsChanges = false

    #expect(throws: LockScreenSaverInstallerError.self) {
        try fixture.coordinator.activate()
    }
    #expect(fixture.preferences.selectedModule == fixture.previousModule)
    #expect(fixture.preferences.idleTime == 0)
    #expect(!FileManager.default.fileExists(atPath: fixture.backupURL.path))
}

@Test func screenSaverRestoreKeepsBackupWhenPreferencesIgnoreUpdate() async throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }

    try fixture.coordinator.activate()
    fixture.preferences.ignoresChanges = true

    #expect(throws: LockScreenSaverInstallerError.self) {
        try fixture.coordinator.restoreIfNeeded()
    }
    #expect(
        fixture.preferences.selectedModule?.pointsTo(
            fixture.destinationURL
        ) == true
    )
    #expect(FileManager.default.fileExists(atPath: fixture.backupURL.path))
}

@Test func failedActivationRestoresExistingScreenSaverBundle() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(
            "AuraFlowScreenSaverRollback-\(UUID().uuidString)",
            isDirectory: true
        )
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
        at: root,
        withIntermediateDirectories: true
    )

    let templateURL = root.appendingPathComponent(
        "Template.saver",
        isDirectory: true
    )
    let destinationURL = root.appendingPathComponent(
        "AuraFlowLockScreen.saver",
        isDirectory: true
    )
    try FileManager.default.createDirectory(
        at: templateURL,
        withIntermediateDirectories: true
    )
    try FileManager.default.createDirectory(
        at: destinationURL,
        withIntermediateDirectories: true
    )
    let newMarkerURL = templateURL.appendingPathComponent("new")
    let oldMarkerURL = destinationURL.appendingPathComponent("old")
    FileManager.default.createFile(
        atPath: newMarkerURL.path,
        contents: Data("new".utf8),
        attributes: nil
    )
    FileManager.default.createFile(
        atPath: oldMarkerURL.path,
        contents: Data("old".utf8),
        attributes: nil
    )
    let videoURL = root.appendingPathComponent("wallpaper.mp4")
    FileManager.default.createFile(
        atPath: videoURL.path,
        contents: Data([0]),
        attributes: nil
    )

    let previousModule = ScreenSaverModulePreference(
        moduleName: "Ventura",
        path: "/System/Library/ExtensionKit/Extensions/Ventura.appex",
        type: 0
    )
    let preferences = InMemoryScreenSaverPreferences(
        selectedModule: previousModule,
        idleTime: 0
    )
    preferences.acceptsChanges = false
    let backupURL = root.appendingPathComponent("preferences.json")
    let installer = LockScreenSaverInstaller(
        fileManager: .default,
        templateURL: templateURL,
        destinationURL: destinationURL,
        preferences: preferences,
        preferenceBackupURL: backupURL,
        signatureVerifier: { _ in }
    )

    await expectAsyncThrowing(LockScreenSaverInstallerError.self) {
        try await installer.install(videoURL: videoURL)
    }
    #expect(
        FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("old").path
        )
    )
    #expect(
        !FileManager.default.fileExists(
            atPath: destinationURL.appendingPathComponent("new").path
        )
    )
}

@Test func terminalSaverInstallsWithoutVideoAndRestoresPreviousSelection() throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }
    let template = fixture.root.appendingPathComponent("Template.saver", isDirectory: true)
    try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)
    let installer = LockScreenSaverInstaller(
        fileManager: .default,
        templateURL: template,
        destinationURL: fixture.destinationURL,
        preferences: fixture.preferences,
        preferenceBackupURL: fixture.root.appendingPathComponent("video-backup.json"),
        terminalPreferenceBackupURL: fixture.root.appendingPathComponent("terminal-backup.json"),
        terminalWallpaperStore: NoopTerminalWallpaperStore(),
        signatureVerifier: { _ in }
    )

    try installer.activateForTerminal()
    #expect(installer.isInstalled)
    #expect(fixture.preferences.selectedModule?.pointsTo(fixture.destinationURL) == true)
    #expect(fixture.preferences.idleTime == 0)
    try installer.restoreAfterTerminal()
    #expect(fixture.preferences.selectedModule == fixture.previousModule)
    #expect(installer.isInstalled)
}

@Test(arguments: [false, true])
func missingOrCorruptSaverBackupNeverSelectsAnUnrequestedSystemSaver(corrupt: Bool) throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }
    try fixture.coordinator.activate()
    let selected = fixture.preferences.selectedModule
    if corrupt { try Data("broken backup".utf8).write(to: fixture.backupURL) }
    else { try FileManager.default.removeItem(at: fixture.backupURL) }
    #expect(throws: (any Error).self) { try fixture.coordinator.restoreIfNeeded() }
    #expect(fixture.preferences.selectedModule == selected)
    #expect(fixture.preferences.idleTime == 0)
}

@Test func screenSaverRefreshInstallsANewEffectsLibraryWithoutChangingTheSelectedWallpaper() throws {
    let fixture = try ScreenSaverSelectionFixture(); defer { fixture.cleanup() }
    let template = fixture.root.appendingPathComponent("Template.saver", isDirectory: true)
    for bundle in [template, fixture.destinationURL] {
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents/Frameworks"), withIntermediateDirectories: true)
        try Data("same-objc-saver".utf8).write(to: bundle.appendingPathComponent("Contents/MacOS/AuraFlowLockScreen"))
    }
    let relative = "Contents/Frameworks/libAuraWallpaperEffects.dylib"
    try Data("old-effects".utf8).write(to: fixture.destinationURL.appendingPathComponent(relative))
    try Data("new-interactive-effects".utf8).write(to: template.appendingPathComponent(relative))
    let movie = fixture.root.appendingPathComponent("user-original.mp4")
    try Data("original-media".utf8).write(to: movie)
    let selected = fixture.preferences.selectedModule
    let installer = LockScreenSaverInstaller(fileManager: .default, templateURL: template,
        destinationURL: fixture.destinationURL, preferences: fixture.preferences,
        preferenceBackupURL: fixture.backupURL, terminalWallpaperStore: NoopTerminalWallpaperStore(), signatureVerifier: { _ in })
    installer.refreshInstalledCompatibilityComponentIfNeeded()
    #expect(try Data(contentsOf: fixture.destinationURL.appendingPathComponent(relative)) == Data("new-interactive-effects".utf8))
    #expect(fixture.preferences.selectedModule == selected && fixture.preferences.idleTime == 0)
    #expect(try Data(contentsOf: movie) == Data("original-media".utf8))
}

private final class FailingWallpaperStore: TerminalScreenSaverStoreCoordinating {
    var failActivate = false
    var failRestore = false
    private(set) var calls: [String] = []
    func activate() throws { try activate(includeDesktop: false) }
    func activate(includeDesktop: Bool) throws {
        calls.append(includeDesktop ? "activate+desktop" : "activate")
        if failActivate { throw CocoaError(.fileWriteUnknown) }
    }
    func restoreIfOwned() throws {
        calls.append("restore")
        if failRestore { throw CocoaError(.fileWriteUnknown) }
    }
    func restoreCurrentDesktopIfOwned() throws { try restoreIfOwned() }
}

/// Terminal and Web wallpapers own only the Lock Screen route. Every change
/// to it restarts WallpaperAgent, so each one ends by putting back the
/// user's Desktop if the agent left its placeholder, success or failure.
@Test(arguments: [false, true])
func terminalAndWebLockScreenChangesPutBackTheUsersDesktop(failing: Bool) throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }
    let template = fixture.root.appendingPathComponent("Template.saver", isDirectory: true)
    try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)
    let terminal = FailingWallpaperStore(), web = FailingWallpaperStore()
    var captures = 0, restores = 0
    let installer = LockScreenSaverInstaller(
        fileManager: .default, templateURL: template, destinationURL: fixture.destinationURL,
        preferences: fixture.preferences,
        preferenceBackupURL: fixture.root.appendingPathComponent("video-backup.json"),
        terminalPreferenceBackupURL: fixture.root.appendingPathComponent("terminal-backup.json"),
        terminalWallpaperStore: terminal, signatureVerifier: { _ in }, webWallpaperStore: web,
        captureDesktopDescriptors: { captures += 1; return { restores += 1; return true } })
    for store in [terminal, web] {
        store.failActivate = failing
        store.failRestore = failing
    }

    let operations: [() throws -> Void] = [
        { try installer.activateForTerminal() },
        { try installer.restoreAfterTerminal() },
        { try installer.restoreAfterTerminal(preferCurrentDesktop: true) },
        { try installer.activateForWeb() },
        { try installer.restoreAfterWeb() },
    ]
    for (index, operation) in operations.enumerated() {
        if failing {
            #expect(throws: (any Error).self) { try operation() }
        } else {
            try operation()
        }
        #expect(captures == index + 1 && restores == index + 1)
    }
    #expect(terminal.calls.contains("activate") && web.calls.contains("activate"))
}

/// The Terminal route takes the Desktop too only when asked, which is
/// while the animation plays on the Desktop and the Lock Screen.
@Test func terminalActivationPassesWhereTheAnimationPlays() throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }
    let template = fixture.root.appendingPathComponent("Template.saver", isDirectory: true)
    try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)
    let terminal = FailingWallpaperStore()
    let installer = LockScreenSaverInstaller(
        fileManager: .default, templateURL: template, destinationURL: fixture.destinationURL,
        preferences: fixture.preferences,
        preferenceBackupURL: fixture.root.appendingPathComponent("video-backup.json"),
        terminalPreferenceBackupURL: fixture.root.appendingPathComponent("terminal-backup.json"),
        terminalWallpaperStore: terminal, signatureVerifier: { _ in },
        webWallpaperStore: NoopTerminalWallpaperStore(),
        captureDesktopDescriptors: { nil })
    try installer.activateForTerminal(includeDesktop: true)
    try installer.activateForTerminal()
    try installer.activateForWeb()
    #expect(terminal.calls == ["activate+desktop", "activate"])
}

@Test func theInstallerUsedByTestsNeverEditsTheSystemWallpaperStore() throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }
    let template = fixture.root.appendingPathComponent("Template.saver", isDirectory: true)
    try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)
    // No injected guard: a fixture installer must not capture the real store.
    let installer = LockScreenSaverInstaller(
        fileManager: .default, templateURL: template, destinationURL: fixture.destinationURL,
        preferences: fixture.preferences,
        preferenceBackupURL: fixture.root.appendingPathComponent("video-backup.json"),
        terminalPreferenceBackupURL: fixture.root.appendingPathComponent("terminal-backup.json"),
        terminalWallpaperStore: NoopTerminalWallpaperStore(), signatureVerifier: { _ in },
        webWallpaperStore: NoopTerminalWallpaperStore())
    let systemStore = WallpaperPlatformConstants.wallpaperStoreURL(homeURL: FileManager.default.homeDirectoryForCurrentUser)
    let before = try? Data(contentsOf: systemStore)
    try installer.activateForTerminal()
    try installer.restoreAfterTerminal()
    try installer.activateForWeb()
    try installer.restoreAfterWeb()
    #expect((try? Data(contentsOf: systemStore)) == before)
}

/// A Desktop video beside a Terminal animation on the Lock Screen: the
/// Terminal route selected AuraFlow and holds the user's saver. Removing both
/// stops them together, in either order; the video removal must not fail for
/// lack of its own backup, and the user's saver comes back.
@Test(arguments: [false, true])
func removingAVideoBesideATerminalLockScreenLeavesTheSaverToTheTerminal(terminalStopsFirst: Bool) throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }
    let template = fixture.root.appendingPathComponent("Template.saver", isDirectory: true)
    try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)
    let installer = LockScreenSaverInstaller(
        fileManager: .default,
        templateURL: template,
        destinationURL: fixture.destinationURL,
        preferences: fixture.preferences,
        preferenceBackupURL: fixture.root.appendingPathComponent("video-backup.json"),
        terminalPreferenceBackupURL: fixture.root.appendingPathComponent("terminal-backup.json"),
        terminalWallpaperStore: NoopTerminalWallpaperStore(),
        signatureVerifier: { _ in }
    )
    try installer.activateForTerminal()
    #expect(fixture.preferences.selectedModule?.pointsTo(fixture.destinationURL) == true)

    if terminalStopsFirst {
        try installer.restoreAfterTerminal()
        try installer.uninstall()
    } else {
        try installer.uninstall()
        #expect(fixture.preferences.selectedModule?.pointsTo(fixture.destinationURL) == true,
                "The Terminal route still plays and restores the saver itself")
        #expect(installer.isInstalled, "The Terminal animation still needs the saver bundle")
        try installer.restoreAfterTerminal()
    }
    #expect(fixture.preferences.selectedModule == fixture.previousModule)
    #expect(fixture.preferences.idleTime == 0)
}

/// With no route holding a backup, a selected AuraFlow saver still cannot be
/// replaced by a guess.
@Test func removingAVideoWithNoSaverBackupAnywhereStillReportsIt() throws {
    let fixture = try ScreenSaverSelectionFixture()
    defer { fixture.cleanup() }
    let template = fixture.root.appendingPathComponent("Template.saver", isDirectory: true)
    try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)
    let installer = LockScreenSaverInstaller(
        fileManager: .default,
        templateURL: template,
        destinationURL: fixture.destinationURL,
        preferences: fixture.preferences,
        preferenceBackupURL: fixture.root.appendingPathComponent("video-backup.json"),
        terminalPreferenceBackupURL: fixture.root.appendingPathComponent("terminal-backup.json"),
        terminalWallpaperStore: NoopTerminalWallpaperStore(),
        signatureVerifier: { _ in }
    )
    try installer.activateForTerminal()
    try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("terminal-backup.json"))
    let selected = fixture.preferences.selectedModule
    #expect(throws: LockScreenSaverInstallerError.self) { try installer.uninstall() }
    #expect(fixture.preferences.selectedModule == selected)
}
