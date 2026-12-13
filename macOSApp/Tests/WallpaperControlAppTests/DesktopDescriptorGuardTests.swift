import Foundation
import Testing
@testable import AuraWallpaperCore

private struct GuardStoreFixture {
    let root: URL
    let storeURL: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AuraFlowDesktopGuard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        storeURL = root.appendingPathComponent("Index.plist")
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func mode(_ provider: String, appearance: String? = nil) throws -> [String: Any] {
        var choice: [String: Any] = ["Provider": provider, "Files": []]
        choice["Configuration"] = try PropertyListSerialization.data(
            fromPropertyList: ["id": provider], format: .binary, options: 0)
        var mode: [String: Any] = ["Content": ["Choices": [choice], "Shuffle": "$null"]]
        if let appearance { mode["Appearance"] = appearance }
        return mode
    }

    func save(_ root: [String: Any]) throws {
        try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0).write(to: storeURL)
    }

    func load() throws -> [String: Any] {
        try #require(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: storeURL), format: nil) as? [String: Any])
    }
}

@Test func aPlaceholderLeftByWallpaperAgentIsReplacedWithTheExactUserDesktop() throws {
    let f = try GuardStoreFixture(); defer { f.cleanup() }
    let sequoia = try f.mode("com.apple.wallpaper.choice.sequoia", appearance: "dark")
    let saver = try f.mode(WallpaperPlatformConstants.screenSaverProviderID)
    try f.save([
        "AllSpacesAndDisplays": ["Type": "individual", "Desktop": sequoia, "Idle": saver],
        "Spaces": ["space": ["Default": ["Type": "linked", "Linked": sequoia]]],
    ])
    let snapshot = try #require(DesktopDescriptorSnapshot.capture(storeURL: f.storeURL))
    #expect(!snapshot.isEmpty)

    // WallpaperAgent's exit flush replaces both Desktops with its placeholder.
    let placeholder = try f.mode("default")
    try f.save([
        "AllSpacesAndDisplays": ["Type": "individual", "Desktop": placeholder, "Idle": saver],
        "Spaces": ["space": ["Default": ["Type": "linked", "Linked": placeholder]]],
    ])
    var stops = 0, starts = 0
    let restored = try snapshot.restoreReplacedDesktops(
        stopWallpaperAgent: { stops += 1 }, startWallpaperAgent: { starts += 1 })

    #expect(restored && stops == 1 && starts == 1)
    let store = try f.load()
    let all = try #require(store["AllSpacesAndDisplays"] as? [String: Any])
    #expect(all["Desktop"] as? NSDictionary == sequoia as NSDictionary)
    #expect(all["Idle"] as? NSDictionary == saver as NSDictionary, "The Lock Screen route stays")
    let space = try #require(((store["Spaces"] as? [String: Any])?["space"] as? [String: Any])?["Default"] as? [String: Any])
    #expect(space["Linked"] as? NSDictionary == sequoia as NSDictionary)
}

@Test func theGuardLeavesANewChoiceAndAuraFlowsOwnRouteAlone() throws {
    let f = try GuardStoreFixture(); defer { f.cleanup() }
    let sequoia = try f.mode("com.apple.wallpaper.choice.sequoia")
    try f.save(["SystemDefault": ["Type": "linked", "Linked": sequoia]])
    let snapshot = try #require(DesktopDescriptorSnapshot.capture(storeURL: f.storeURL))

    // The user picked another wallpaper, and AuraFlow's shared route took
    // another display: neither is a placeholder.
    let chosen = try f.mode("com.apple.wallpaper.choice.monterey")
    let saver = try f.mode(WallpaperPlatformConstants.screenSaverProviderID)
    try f.save(["SystemDefault": ["Type": "individual", "Desktop": chosen, "Idle": saver]])
    let before = try Data(contentsOf: f.storeURL)
    var stops = 0
    #expect(try snapshot.restoreReplacedDesktops(stopWallpaperAgent: { stops += 1 }, startWallpaperAgent: {}) == false)
    let after = try Data(contentsOf: f.storeURL)
    #expect(stops == 0 && after == before)

    try f.save(["SystemDefault": ["Type": "individual", "Desktop": saver, "Idle": saver]])
    #expect(try snapshot.restoreReplacedDesktops(stopWallpaperAgent: { stops += 1 }, startWallpaperAgent: {}) == false)
    #expect(stops == 0)
}

@Test func aStockDesktopIsNeverTakenAsTheUsersChoice() throws {
    let f = try GuardStoreFixture(); defer { f.cleanup() }
    try f.save(["SystemDefault": ["Type": "linked", "Linked": try f.mode("default")]])
    let snapshot = try #require(DesktopDescriptorSnapshot.capture(storeURL: f.storeURL))
    #expect(snapshot.isEmpty)
    var stops = 0
    #expect(try snapshot.restoreReplacedDesktops(stopWallpaperAgent: { stops += 1 }, startWallpaperAgent: {}) == false)
    #expect(stops == 0)
}

@Test func aRepairAfterTheAgentsExitFlushStillWins() throws {
    let f = try GuardStoreFixture(); defer { f.cleanup() }
    let sequoia = try f.mode("com.apple.wallpaper.choice.sequoia")
    try f.save(["SystemDefault": ["Type": "linked", "Linked": sequoia]])
    let snapshot = try #require(DesktopDescriptorSnapshot.capture(storeURL: f.storeURL))
    try f.save(["SystemDefault": ["Type": "linked", "Linked": try f.mode("default")]])
    // Stopping the agent flushes its placeholder once more: the repair is
    // built from the store it left, not from the earlier read.
    let restored = try snapshot.restoreReplacedDesktops(
        stopWallpaperAgent: { try f.save(["SystemDefault": ["Type": "linked", "Linked": try f.mode("default")], "Flushed": true]) },
        startWallpaperAgent: {})
    #expect(restored)
    let store = try f.load()
    #expect(store["Flushed"] as? Bool == true)
    #expect((store["SystemDefault"] as? [String: Any])?["Linked"] as? NSDictionary == sequoia as NSDictionary)
}
