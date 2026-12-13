import AuraWallpaperCore
import Foundation
import Testing
@testable import WallpaperControlApp

private final class TerminalSaverStoreFixture {
    let root: URL
    let storeURL: URL
    let journalURL: URL
    let saverURL: URL
    var stopCount = 0
    var startCount = 0

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AuraFlowTerminalSaverStore-\(UUID().uuidString)", isDirectory: true
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        storeURL = root.appendingPathComponent("Index.plist")
        journalURL = root.appendingPathComponent("backup.json")
        saverURL = root.appendingPathComponent("AuraFlowLockScreen.saver", isDirectory: true)
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func coordinator() -> TerminalScreenSaverStoreCoordinator {
        TerminalScreenSaverStoreCoordinator(
            storeURL: storeURL,
            journalURL: journalURL,
            saverURL: saverURL,
            stopWallpaperAgent: { [self] in stopCount += 1 },
            startWallpaperAgent: { [self] in startCount += 1 }
        )
    }

    func mode(provider: String, config: [String: Any] = [:]) throws -> [String: Any] {
        ["Content": ["Choices": [[
            "Provider": provider,
            "Files": [],
            "Configuration": try PropertyListSerialization.data(
                fromPropertyList: config, format: .binary, options: 0
            ),
        ]]]]
    }

    func save(_ root: [String: Any]) throws {
        try PropertyListSerialization.data(
            fromPropertyList: root, format: .binary, options: 0
        ).write(to: storeURL, options: .atomic)
    }

    func load() throws -> [String: Any] {
        try PropertyListSerialization.propertyList(
            from: Data(contentsOf: storeURL), format: nil
        ) as! [String: Any]
    }

    func provider(_ mode: Any?) -> String? {
        guard let mode = mode as? [String: Any],
              let content = mode["Content"] as? [String: Any],
              let choices = content["Choices"] as? [[String: Any]] else { return nil }
        return choices.first?["Provider"] as? String
    }
}

@Test func terminalSaverSelectsModernIdleWithoutChangingDesktopAndRestoresLinkedRoute() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID)
    let oldIdle = try fixture.mode(provider: WallpaperPlatformConstants.aerialProviderID)
    try fixture.save([
        "AllSpacesAndDisplays": ["Type": "linked", "Linked": desktop],
        "SystemDefault": ["Type": "individual", "Desktop": desktop, "Idle": oldIdle],
    ])
    let coordinator = fixture.coordinator()
    try coordinator.activate()
    try coordinator.activate()
    let active = try fixture.load()
    let all = active["AllSpacesAndDisplays"] as! [String: Any]
    let system = active["SystemDefault"] as! [String: Any]
    #expect(fixture.provider(all["Desktop"]) == WallpaperPlatformConstants.imageProviderID)
    #expect(fixture.provider(all["Idle"]) == WallpaperPlatformConstants.screenSaverProviderID)
    #expect(fixture.provider(system["Idle"]) == WallpaperPlatformConstants.screenSaverProviderID)
    let idle = all["Idle"] as! [String: Any]
    let content = idle["Content"] as! [String: Any]
    let choice = (content["Choices"] as! [[String: Any]])[0]
    let config = try PropertyListSerialization.propertyList(
        from: choice["Configuration"] as! Data, format: nil
    ) as! [String: Any]
    #expect((config["module"] as? [String: String])?["relative"]
        == URL(fileURLWithPath: fixture.saverURL.path, isDirectory: false).absoluteString)
    #expect(fixture.stopCount == 2)
    #expect(fixture.startCount == 2)
    #expect(FileManager.default.fileExists(atPath: fixture.journalURL.path))

    try coordinator.restoreIfOwned()
    let restored = try fixture.load()
    let restoredAll = restored["AllSpacesAndDisplays"] as! [String: Any]
    let restoredSystem = restored["SystemDefault"] as! [String: Any]
    #expect(restoredAll["Type"] as? String == "linked")
    #expect(fixture.provider(restoredAll["Linked"]) == WallpaperPlatformConstants.imageProviderID)
    #expect(restoredAll["Idle"] == nil)
    #expect(fixture.provider(restoredSystem["Idle"]) == WallpaperPlatformConstants.aerialProviderID)
    #expect(fixture.stopCount == 3)
    #expect(fixture.startCount == 3)
    #expect(!FileManager.default.fileExists(atPath: fixture.journalURL.path))
}

@Test func terminalSaverRearmsWallpaperAgentWhenItsRouteIsAlreadySelected() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID)
    let saverURL = URL(fileURLWithPath: fixture.saverURL.standardizedFileURL.path, isDirectory: false)
    let selectedSaver = try fixture.mode(
        provider: WallpaperPlatformConstants.screenSaverProviderID,
        config: ["module": ["relative": saverURL.absoluteString]]
    )
    try fixture.save(["SystemDefault": [
        "Type": "individual", "Desktop": desktop, "Idle": selectedSaver,
    ]])

    try fixture.coordinator().activate()

    #expect(fixture.stopCount == 1)
    #expect(fixture.startCount == 1)
    #expect(!FileManager.default.fileExists(atPath: fixture.journalURL.path))
    let system = try fixture.load()["SystemDefault"] as! [String: Any]
    #expect(fixture.provider(system["Idle"]) == WallpaperPlatformConstants.screenSaverProviderID)
}

@Test func savedDefaultPlaceholderCannotBecomeTheRestoredUserWallpaper() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let unresolved = try fixture.mode(provider: "default")
    try fixture.save(["SystemDefault": ["Type": "linked", "Linked": unresolved]])
    let coordinator = fixture.coordinator()
    try coordinator.activate()
    let selected = try Data(contentsOf: fixture.storeURL)
    let stops = fixture.stopCount

    #expect(throws: TerminalScreenSaverStoreCoordinator.StoreError.self) { try coordinator.restoreIfOwned() }
    #expect(try Data(contentsOf: fixture.storeURL) == selected)
    #expect(fixture.stopCount == stops)
    #expect(FileManager.default.fileExists(atPath: fixture.journalURL.path))
}

@Test func terminalSaverSelectsEveryDisplayAndRestoresEachPreviousIdle() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID)
    let first = try fixture.mode(provider: "first-saver")
    let second = try fixture.mode(provider: "second-saver")
    try fixture.save([
        "Displays": [
            "one": ["Type": "individual", "Desktop": desktop, "Idle": first],
            "two": ["Type": "individual", "Desktop": desktop, "Idle": second],
        ],
    ])
    let coordinator = fixture.coordinator()
    try coordinator.activate()
    let active = try fixture.load()["Displays"] as! [String: [String: Any]]
    #expect(fixture.provider(active["one"]?["Idle"]) == WallpaperPlatformConstants.screenSaverProviderID)
    #expect(fixture.provider(active["two"]?["Idle"]) == WallpaperPlatformConstants.screenSaverProviderID)

    try coordinator.restoreIfOwned()
    let restored = try fixture.load()["Displays"] as! [String: [String: Any]]
    #expect(fixture.provider(restored["one"]?["Idle"]) == "first-saver")
    #expect(fixture.provider(restored["two"]?["Idle"]) == "second-saver")
}

@Test func terminalSaverRestorePreservesUserChangedScreenSaverChoice() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID)
    let oldIdle = try fixture.mode(provider: WallpaperPlatformConstants.aerialProviderID)
    try fixture.save(["SystemDefault": [
        "Type": "individual", "Desktop": desktop, "Idle": oldIdle,
    ]])
    let coordinator = fixture.coordinator()
    try coordinator.activate()
    var root = try fixture.load()
    var system = root["SystemDefault"] as! [String: Any]
    system["Idle"] = try fixture.mode(provider: "user-chosen-saver")
    root["SystemDefault"] = system
    try fixture.save(root)

    try coordinator.restoreIfOwned()
    let restored = try fixture.load()["SystemDefault"] as! [String: Any]
    #expect(fixture.provider(restored["Idle"]) == "user-chosen-saver")
    #expect(!FileManager.default.fileExists(atPath: fixture.journalURL.path))
}

@Test func terminalSaverRebasesWallpaperAgentShutdownWrite() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID)
    try fixture.save(["SystemDefault": ["Type": "individual", "Desktop": desktop]])
    var shutdowns = 0
    let coordinator = TerminalScreenSaverStoreCoordinator(
        storeURL: fixture.storeURL,
        journalURL: fixture.journalURL,
        saverURL: fixture.saverURL,
        stopWallpaperAgent: {
            shutdowns += 1
            guard shutdowns == 1 else { return }
            try fixture.save(["SystemDefault": [
                "Type": "individual", "Desktop": desktop, "Idle": try fixture.mode(provider: "new-choice"),
            ]])
        },
        startWallpaperAgent: {}
    )
    try coordinator.activate()
    let active = try fixture.load()["SystemDefault"] as! [String: Any]
    #expect(fixture.provider(active["Idle"]) == WallpaperPlatformConstants.screenSaverProviderID)
    try coordinator.restoreIfOwned()
    let restored = try fixture.load()["SystemDefault"] as! [String: Any]
    #expect(fixture.provider(restored["Idle"]) == "new-choice")
}

@Test func terminalSaverWaitsForNewWallpaperAgentInsteadOfOpenExit() {
    var samples: [Set<Int32>] = [[41], [41], [72]]
    var polls = 0
    let ready = TerminalScreenSaverStoreCoordinator.waitForFreshWallpaperAgent(
        excluding: [41],
        processIDs: {
            polls += 1
            return samples.removeFirst()
        },
        sleep: { _ in }
    )
    #expect(ready)
    #expect(polls == 3)
}

@Test func terminalSaverDoesNotLaunchWallpaperAgentTwiceAfterLaunchFailure() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID)
    try fixture.save(["SystemDefault": ["Type": "individual", "Desktop": desktop]])
    var starts = 0
    let coordinator = TerminalScreenSaverStoreCoordinator(
        storeURL: fixture.storeURL,
        journalURL: fixture.journalURL,
        saverURL: fixture.saverURL,
        stopWallpaperAgent: {},
        startWallpaperAgent: {
            starts += 1
            throw TerminalScreenSaverStoreCoordinator.StoreError.wallpaperAgentUnavailable
        }
    )
    #expect(throws: TerminalScreenSaverStoreCoordinator.StoreError.self) {
        try coordinator.activate()
    }
    #expect(starts == 1)
}

@Test func terminalSaverCheckboxOffRestoresCurrentUserDesktopInsteadOfOldIdle() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID, config: ["user": "original"])
    let oldIdle = try fixture.mode(provider: WallpaperPlatformConstants.aerialProviderID, config: ["asset": "Golden Gate"])
    try fixture.save(["SystemDefault": ["Type": "individual", "Desktop": desktop, "Idle": oldIdle]])
    let coordinator = fixture.coordinator()
    try coordinator.activate()
    var active = try fixture.load()
    let latestDesktop = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID, config: ["user": "new selection"])
    var route = active["SystemDefault"] as! [String: Any]
    route["Desktop"] = latestDesktop
    active["SystemDefault"] = route
    try fixture.save(active)
    try coordinator.restoreCurrentDesktopIfOwned()
    let restored = (try fixture.load())["SystemDefault"] as! [String: Any]
    #expect((restored["Idle"] as? NSDictionary)?.isEqual(latestDesktop) == true)
    #expect((restored["Desktop"] as? NSDictionary)?.isEqual(latestDesktop) == true)
    #expect(!FileManager.default.fileExists(atPath: fixture.journalURL.path))
}

@Test func terminalSaverRepairsRestoredSystemDefaultWhileKeepingDesktopAndOriginalBackup() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID, config: ["source": "user-desktop"])
    let fallback = try fixture.mode(provider: WallpaperPlatformConstants.screenSaverProviderID,
        config: ["module": ["relative": "file:///System/Library/ExtensionKit/Extensions/Ventura.appex/"]])
    try fixture.save([
        "AllSpacesAndDisplays": ["Type": "individual", "Desktop": desktop, "Idle": fallback],
        "SystemDefault": ["Type": "individual", "Desktop": desktop, "Idle": fallback],
        "Spaces": ["space": ["Default": ["Type": "individual", "Desktop": desktop, "Idle": fallback]]],
    ])
    let coordinator = fixture.coordinator()
    try coordinator.activate()
    let backup = try Data(contentsOf: fixture.journalURL)
    var drifted = try fixture.load()
    var system = drifted["SystemDefault"] as! [String: Any]
    system["Idle"] = fallback
    drifted["SystemDefault"] = system
    var spaces = drifted["Spaces"] as! [String: Any]
    var space = spaces["space"] as! [String: Any]
    var spaceDefault = space["Default"] as! [String: Any]
    spaceDefault["Idle"] = fallback
    space["Default"] = spaceDefault
    spaces["space"] = space
    drifted["Spaces"] = spaces
    try fixture.save(drifted)

    let recovery = ScreenSaverRouteRecovery(storeURL: fixture.storeURL, journalURL: fixture.journalURL, saverURL: fixture.saverURL)
    #expect(try recovery.recoverIfNeeded())
    let recovered = try fixture.load()
    let newSystem = recovered["SystemDefault"] as! [String: Any]
    #expect(fixture.provider(newSystem["Idle"]) == WallpaperPlatformConstants.screenSaverProviderID)
    let all = recovered["AllSpacesAndDisplays"] as! [String: Any]
    let desiredContent = (all["Idle"] as! [String: Any])["Content"]
    #expect(((newSystem["Idle"] as? [String: Any])?["Content"] as? NSDictionary)?.isEqual(desiredContent) == true)
    #expect((newSystem["Desktop"] as? NSDictionary)?.isEqual(desktop) == true)
    let newSpaces = recovered["Spaces"] as! [String: Any]
    let newSpace = newSpaces["space"] as! [String: Any]
    let newDefault = newSpace["Default"] as! [String: Any]
    #expect(((newDefault["Idle"] as? [String: Any])?["Content"] as? NSDictionary)?.isEqual(desiredContent) == true)
    #expect(try Data(contentsOf: fixture.journalURL) == backup)
    #expect(fixture.stopCount == 1 && fixture.startCount == 1)
    #expect(try !recovery.recoverIfNeeded())
    try coordinator.restoreIfOwned()
    #expect((try fixture.load()["SystemDefault"] as? NSDictionary)?.isEqual(system) == true)
}

@Test func saverRouteRecoveryNeverOverwritesExplicitChoicesOrRecreatesRemovedOwnership() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID)
    try fixture.save([
        "AllSpacesAndDisplays": ["Desktop": desktop],
        "SystemDefault": ["Desktop": desktop],
    ])
    try fixture.coordinator().activate()
    var changed = try fixture.load()
    var system = changed["SystemDefault"] as! [String: Any]
    system["Idle"] = try fixture.mode(provider: "user-explicit-choice")
    changed["SystemDefault"] = system
    try fixture.save(changed)
    let recovery = ScreenSaverRouteRecovery(storeURL: fixture.storeURL, journalURL: fixture.journalURL, saverURL: fixture.saverURL)
    let before = try Data(contentsOf: fixture.storeURL)
    #expect(try !recovery.recoverIfNeeded())
    #expect(try Data(contentsOf: fixture.storeURL) == before)
    try FileManager.default.removeItem(at: fixture.journalURL)
    #expect(try !recovery.recoverIfNeeded())
    #expect(try !recovery.recoverIfNeeded(shouldProceed: { false }))
}

@Test func saverRouteRecoveryRejectsAnOffTransitionDuringItsRead() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID)
    try fixture.save(["AllSpacesAndDisplays": ["Desktop": desktop], "SystemDefault": ["Desktop": desktop]])
    try fixture.coordinator().activate()
    var changed = try fixture.load()
    changed["SystemDefault"] = ["Desktop": desktop]
    try fixture.save(changed)
    let before = try Data(contentsOf: fixture.storeURL)
    let recovery = ScreenSaverRouteRecovery(storeURL: fixture.storeURL, journalURL: fixture.journalURL, saverURL: fixture.saverURL)
    var checks = 0
    #expect(try !recovery.recoverIfNeeded { checks += 1; return checks == 1 })
    #expect(checks == 2)
    #expect(try Data(contentsOf: fixture.storeURL) == before)
}

@Test func newDisplayRemovalRestoresTheCurrentUserWallpaperInsteadOfASystemDefault() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    var desktop = try fixture.mode(provider: "com.apple.wallpaper.choice.sequoia")
    var content = desktop["Content"] as! [String: Any]
    content["EncodedOptionValues"] = try PropertyListSerialization.data(fromPropertyList: ["values": ["appearance": "automatic"]], format: .binary, options: 0)
    desktop["Content"] = content
    try fixture.save(["SystemDefault": ["Desktop": desktop, "Idle": try fixture.mode(provider: "user-saver")]])
    let coordinator = fixture.coordinator()
    try coordinator.activate()
    var active = try fixture.load()
    let selected = active["SystemDefault"] as! [String: Any]
    active["Displays"] = ["new-display": ["Desktop": desktop, "Idle": selected["Idle"]!]]
    try fixture.save(active)
    try coordinator.restoreIfOwned()
    let displays = try #require(try fixture.load()["Displays"] as? [String: [String: Any]])
    #expect((displays["new-display"]?["Idle"] as? NSDictionary)?.isEqual(desktop) == true)
}

@Test func unknownOriginalWallpaperNeverClearsTheRouteToAnArbitraryDefault() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let selected = try fixture.mode(provider: WallpaperPlatformConstants.screenSaverProviderID,
        config: ["module": ["relative": URL(fileURLWithPath: fixture.saverURL.path, isDirectory: false).absoluteString]])
    try fixture.save(["SystemDefault": ["Idle": selected]])
    try Data("{\"routes\":[]}".utf8).write(to: fixture.journalURL)
    let original = try Data(contentsOf: fixture.storeURL)
    #expect(throws: (any Error).self) { try fixture.coordinator().restoreIfOwned() }
    #expect(try Data(contentsOf: fixture.storeURL) == original)
    #expect(fixture.stopCount == 0)
}

/// After unlock, WallpaperAgent's exit flush can write its cached lock-session
/// Desktop (the saver) back over the restored Desktop. The Terminal runtime
/// never owned the Desktop: activating or removing it puts back the user's
/// exact Desktop, unless a lock is still in progress.
@Test func terminalSaverTakesALeftoverLockSessionSaverOffTheDesktop() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: "com.apple.wallpaper.choice.sequoia", config: ["values": [:]])
    let oldIdle = try fixture.mode(provider: WallpaperPlatformConstants.aerialProviderID)
    try fixture.save(["AllSpacesAndDisplays": ["Type": "individual", "Desktop": desktop, "Idle": oldIdle]])
    let coordinator = fixture.coordinator()
    try coordinator.activate()

    func leaveSaverOnDesktop() throws {
        var store = try fixture.load()
        var all = store["AllSpacesAndDisplays"] as! [String: Any]
        all["Desktop"] = all["Idle"]
        store["AllSpacesAndDisplays"] = all
        try fixture.save(store)
    }
    func desktopNow() throws -> NSDictionary? {
        (try fixture.load()["AllSpacesAndDisplays"] as? [String: Any])?["Desktop"] as? NSDictionary
    }

    // During a lock the promotion stays.
    try leaveSaverOnDesktop()
    let lockSession = fixture.journalURL.appendingPathExtension("lock-session")
    try Data("[]".utf8).write(to: lockSession)
    try coordinator.activate()
    #expect(fixture.provider(try desktopNow()) == WallpaperPlatformConstants.screenSaverProviderID)
    try FileManager.default.removeItem(at: lockSession)

    // Unlocked: the next activation puts the user's Desktop back, Idle stays ours.
    try coordinator.activate()
    #expect(try desktopNow()?.isEqual(desktop) == true)
    let all = try fixture.load()["AllSpacesAndDisplays"] as! [String: Any]
    #expect(fixture.provider(all["Idle"]) == WallpaperPlatformConstants.screenSaverProviderID)

    // Removal does the same.
    try leaveSaverOnDesktop()
    try coordinator.restoreIfOwned()
    #expect(try desktopNow()?.isEqual(desktop) == true)
    let restored = try fixture.load()["AllSpacesAndDisplays"] as! [String: Any]
    #expect(fixture.provider(restored["Idle"]) == WallpaperPlatformConstants.aerialProviderID)
}

/// On the Desktop and the Lock Screen the saver also backs the Desktop route,
/// so macOS's lock and unlock transitions animate the Terminal wallpaper, not
/// the user's wallpaper behind its window. Lock Screen only gives the user's
/// exact Desktop back, ↩ takes it again, and Stop restores the original.
@Test func terminalSaverSharesTheDesktopOnlyWhileItPlaysThere() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let desktop = try fixture.mode(provider: "com.apple.wallpaper.choice.sequoia", config: ["appearance": "dark"])
    let oldIdle = try fixture.mode(provider: WallpaperPlatformConstants.aerialProviderID)
    let original: [String: Any] = ["AllSpacesAndDisplays": ["Type": "individual", "Desktop": desktop, "Idle": oldIdle]]
    try fixture.save(original)
    let coordinator = fixture.coordinator()
    func route() throws -> [String: Any] { try fixture.load()["AllSpacesAndDisplays"] as! [String: Any] }

    try coordinator.activate(includeDesktop: true)
    #expect(fixture.provider(try route()["Desktop"]) == WallpaperPlatformConstants.screenSaverProviderID)
    #expect(fixture.provider(try route()["Idle"]) == WallpaperPlatformConstants.screenSaverProviderID)

    // Lock Screen only: the user's exact Desktop, Idle stays ours.
    try coordinator.activate(includeDesktop: false)
    #expect((try route()["Desktop"] as? NSDictionary)?.isEqual(desktop) == true)
    #expect(fixture.provider(try route()["Idle"]) == WallpaperPlatformConstants.screenSaverProviderID)
    // Repeating it changes nothing.
    try coordinator.activate(includeDesktop: false)
    #expect((try route()["Desktop"] as? NSDictionary)?.isEqual(desktop) == true)

    // Back on the Desktop, then Stop: everything is as the user had it.
    try coordinator.activate(includeDesktop: true)
    #expect(fixture.provider(try route()["Desktop"]) == WallpaperPlatformConstants.screenSaverProviderID)
    try coordinator.restoreCurrentDesktopIfOwned()
    #expect(NSDictionary(dictionary: try fixture.load()).isEqual(to: original))
    #expect(!FileManager.default.fileExists(atPath: fixture.journalURL.path))
}

/// A Desktop the user picked while the animation played only on the Lock
/// Screen is the one a later shared Start saves and Stop restores.
@Test func terminalSaverSavesTheDesktopChosenDuringLockScreenOnly() throws {
    let fixture = try TerminalSaverStoreFixture()
    defer { fixture.cleanup() }
    let first = try fixture.mode(provider: "com.apple.wallpaper.choice.sequoia")
    let chosen = try fixture.mode(provider: WallpaperPlatformConstants.imageProviderID, config: ["url": "file:///Users/u/Pictures/sea.heic"])
    let oldIdle = try fixture.mode(provider: WallpaperPlatformConstants.aerialProviderID)
    try fixture.save(["AllSpacesAndDisplays": ["Type": "individual", "Desktop": first, "Idle": oldIdle]])
    let coordinator = fixture.coordinator()
    try coordinator.activate(includeDesktop: true)
    try coordinator.activate(includeDesktop: false)

    var store = try fixture.load()
    var all = store["AllSpacesAndDisplays"] as! [String: Any]
    all["Desktop"] = chosen
    store["AllSpacesAndDisplays"] = all
    try fixture.save(store)

    try coordinator.activate(includeDesktop: true)
    try coordinator.restoreCurrentDesktopIfOwned()
    let restored = try fixture.load()["AllSpacesAndDisplays"] as! [String: Any]
    #expect((restored["Desktop"] as? NSDictionary)?.isEqual(chosen) == true)
    #expect(fixture.provider(restored["Idle"]) == WallpaperPlatformConstants.aerialProviderID)
}
