import AppKit
import Combine
import Testing
@testable import WallpaperControlApp

/// The menu bar item is never installed here, so the user's menu bar is left alone.
@Suite @MainActor
struct AuraFlowStatusMenuTests {
    private final class Recorder {
        var state = AuraFlowStatusMenuState(
            nowPlayingTitle: "Sakura", nowPlayingDetail: "Preview · not applied yet",
            primaryTitle: "Set Wallpaper", canPerformPrimary: true,
            destinationTitle: "Lock Screen Only", canChangeDestination: false,
            canChooseWallpaper: true, canOpenSettings: true, canOpenPerformance: true, canRemove: false)
        var stateReads = 0
        var performed: [AuraFlowStatusMenuAction] = []
        var opened = 0
        var now = Date(timeIntervalSinceReferenceDate: 1_000)
    }

    private func makeMenu(_ recorder: Recorder, changes: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher()) -> AuraFlowStatusMenu {
        AuraFlowStatusMenu(
            state: { recorder.stateReads += 1; return recorder.state },
            perform: { recorder.performed.append($0) },
            willOpen: { recorder.opened += 1 },
            changes: changes,
            now: { recorder.now }
        )
    }

    private func open(_ statusMenu: AuraFlowStatusMenu) {
        statusMenu.menuNeedsUpdate(statusMenu.menu)
        statusMenu.menuWillOpen(statusMenu.menu)
    }

    private static let actionTitles = ["Set Wallpaper", "Lock Screen Only", "Wallpaper Catalog", "Downloaded Wallpapers",
                                       "Terminal Animations…", "Open File…", "Open AuraFlow", "Settings…",
                                       "Performance", "Remove Wallpaper…", "Quit AuraFlow"]

    @Test func theMenuMirrorsTheMainWindowAndReadsTheAppStateOnlyWhenItOpens() {
        let recorder = Recorder()
        let statusMenu = makeMenu(recorder)
        #expect(recorder.stateReads == 0, "Nothing runs for the menu bar while the menu is closed")

        open(statusMenu)
        #expect(recorder.stateReads == 1 && recorder.opened == 1)
        let menu = statusMenu.menu
        #expect(menu.items.filter { $0.representedObject != nil && !$0.isHidden }.map(\.title) == Self.actionTitles)
        // First what plays and where, then the actions.
        let header = menu.items[0]
        #expect(header.title.hasPrefix("Sakura") && !header.isEnabled)
        #expect(header.attributedTitle?.string == "Sakura\nPreview · not applied yet")
        func enabled(_ title: String) -> Bool? { menu.items.first { $0.title == title }?.isEnabled }
        #expect(enabled("Set Wallpaper") == true && enabled("Lock Screen Only") == false)
        #expect(enabled("Remove Wallpaper…") == false && enabled("Wallpaper Catalog") == true)

        // Another wallpaper chosen while one plays: the main item applies it.
        recorder.state.nowPlayingTitle = "Ocean"
        recorder.state.nowPlayingDetail = "Desktop + Lock Screen · Playing · Previewing “Forest” — press Apply to switch"
        recorder.state.primaryTitle = "Apply"
        recorder.state.destinationTitle = "Lock Screen Only"
        recorder.state.canChangeDestination = true
        recorder.state.canRemove = true
        recorder.state.currentPlaybackTitle = "Resume Current Wallpaper"
        recorder.state.canToggleCurrentPlayback = true
        recorder.state.canKeepCurrent = true
        #expect(recorder.stateReads == 1)
        open(statusMenu)
        #expect(recorder.stateReads == 2)
        // The playing wallpaper stays in reach while another one is in the preview.
        #expect(Array(menu.items.filter { $0.representedObject != nil && !$0.isHidden }.map(\.title).prefix(4))
                == ["Apply", "Lock Screen Only", "Resume Current Wallpaper", "Keep Current Wallpaper"])
        #expect(menu.items[0].attributedTitle?.string.hasPrefix("Ocean\nDesktop + Lock Screen") == true)
        #expect(enabled("Apply") == true && enabled("Lock Screen Only") == true && enabled("Remove Wallpaper…") == true)
        #expect(!menu.autoenablesItems)
    }

    @Test func anOpenMenuFollowsTheAppAndAClosedOneIgnoresIt() async throws {
        let recorder = Recorder()
        let changes = PassthroughSubject<Void, Never>()
        let statusMenu = makeMenu(recorder, changes: changes.eraseToAnyPublisher())
        func settle() async throws {
            // Changes reach the menu through the main queue.
            for _ in 0..<5 { try await Task.sleep(for: .milliseconds(20)) }
        }

        changes.send(())
        try await settle()
        #expect(recorder.stateReads == 0, "A closed menu does not follow the app")

        open(statusMenu)
        #expect(recorder.stateReads == 1 && statusMenu.isOpen)
        let items = statusMenu.menu.items
        let primary = try #require(items.first { $0.title == "Set Wallpaper" })
        let destination = try #require(items.first { $0.title == "Lock Screen Only" })
        let remove = try #require(items.first { $0.title == "Remove Wallpaper…" })
        #expect(primary.isEnabled && !destination.isEnabled && !remove.isEnabled)

        // The wallpaper starts while the menu is open.
        recorder.state.primaryTitle = "Pause"
        recorder.state.canChangeDestination = true
        recorder.state.canRemove = true
        recorder.state.nowPlayingDetail = "Desktop + Lock Screen · Playing"
        for _ in 0..<5 { changes.send(()) }
        try await settle()
        #expect(recorder.stateReads == 2, "A burst of changes updates the open menu once")
        #expect(statusMenu.menu.items.elementsEqual(items, by: ===), "The open menu is updated in place")
        #expect(primary.title == "Pause" && destination.isEnabled && remove.isEnabled)
        #expect(items[0].attributedTitle?.string.hasSuffix("Playing") == true)

        statusMenu.menuDidClose(statusMenu.menu)
        #expect(!statusMenu.isOpen)
        recorder.state.canRemove = false
        changes.send(())
        try await settle()
        #expect(recorder.stateReads == 2 && remove.isEnabled, "A closed menu does not follow the app")
    }

    @Test func aClickWhileTheMenuIsStillOpeningOnlyOpensTheWindowOrQuits() {
        let recorder = Recorder()
        let statusMenu = makeMenu(recorder)
        open(statusMenu)

        recorder.now += 0.1
        for action in [AuraFlowStatusMenuAction.primary, .destination, .currentPlayback, .keepCurrent, .catalog, .downloaded, .terminal,
                       .chooseVideo, .settings, .performance, .remove] {
            statusMenu.choose(action)
        }
        statusMenu.choose(.openWindow)
        #expect(recorder.performed == [.openWindow])

        recorder.now += 0.4
        statusMenu.choose(.destination)
        statusMenu.choose(.quit)
        #expect(recorder.performed == [.openWindow, .destination, .quit])
    }

    @Test func everyItemRunsItsOwnAction() throws {
        let recorder = Recorder()
        recorder.state.canChangeDestination = true
        recorder.state.canRemove = true
        let statusMenu = makeMenu(recorder)
        open(statusMenu)
        recorder.now += 1

        // What AppKit does when an item is clicked: send its action to its target.
        func click(_ item: NSMenuItem) {
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }
        for item in statusMenu.menu.items where item.representedObject != nil { click(item) }
        #expect(recorder.performed == [.primary, .destination, .returnToDesktop, .currentPlayback, .keepCurrent, .catalog, .downloaded, .terminal, .chooseVideo,
                                       .openWindow, .settings, .performance, .remove, .quit])
    }

    @Test func theItemKeepsThePlaceAndVisibilityOfTheEarlierItem() {
        // macOS saved the SwiftUI item's place and visibility under the name it
        // gives a process's first status item.
        #expect(AuraFlowStatusMenu.autosaveName == "Item-0")
    }

    @Test func theIconIsATemplateThatDrawsAtAnyScale() throws {
        let icon = AuraFlowStatusMenu.icon
        #expect(icon.isTemplate)
        #expect(icon.size == NSSize(width: 18, height: 18))
        for scale in [1.0, 2.0] {
            var rect = NSRect(x: 0, y: 0, width: 18 * scale, height: 18 * scale)
            let image = try #require(icon.cgImage(forProposedRect: &rect, context: nil, hints: nil))
            let bitmap = NSBitmapImageRep(cgImage: image)
            var inked = 0
            for x in 0..<bitmap.pixelsWide { for y in 0..<bitmap.pixelsHigh where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { inked += 1 } }
            #expect(inked > Int(20 * scale * scale), "The outline, wave and loop are drawn")
        }
    }
}
