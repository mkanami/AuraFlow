import AppKit
import Combine
import Testing
@testable import WallpaperControlApp

/// The menu bar item is never installed here, so the user's menu bar is left alone.
@Suite @MainActor
struct AuraFlowStatusMenuTests {
    private final class Recorder {
        var state = AuraFlowStatusMenuState(canStart: true, canLock: false, playbackTitle: "Pause",
            canTogglePlayback: true, canRemove: false, canChangeWallpaper: true)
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

    @Test func theMenuReadsTheAppStateOnlyWhenItOpens() {
        let recorder = Recorder()
        let statusMenu = makeMenu(recorder)
        #expect(recorder.stateReads == 0, "Nothing runs for the menu bar while the menu is closed")

        open(statusMenu)
        #expect(recorder.stateReads == 1 && recorder.opened == 1)
        let titles = statusMenu.menu.items.map(\.title)
        #expect(titles == ["Open AuraFlow", "", "Start", "Lock", "Pause", "Remove Wallpaper", "Change Wallpaper…",
                           "Wallpaper Catalog", "Terminal Wallpaper…", "", "Quit AuraFlow"])
        func enabled(_ title: String) -> Bool? { statusMenu.menu.items.first { $0.title == title }?.isEnabled }
        #expect(enabled("Start") == true && enabled("Lock") == false && enabled("Pause") == true)
        #expect(enabled("Remove Wallpaper") == false && enabled("Change Wallpaper…") == true)
        #expect(statusMenu.menu.items.first { $0.title == "Change Wallpaper…" }?.submenu?.items.map(\.title)
            == ["Choose video or image…"])

        recorder.state.canStart = false
        recorder.state.playbackTitle = "Resume"
        recorder.state.canRemove = true
        #expect(recorder.stateReads == 1)
        open(statusMenu)
        #expect(recorder.stateReads == 2)
        #expect(enabled("Start") == false && enabled("Resume") == true && enabled("Remove Wallpaper") == true)
        #expect(!statusMenu.menu.autoenablesItems)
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
        let (start, playback, remove) = (items[2], items[4], items[5])
        #expect(start.title == "Start" && playback.title == "Pause" && remove.title == "Remove Wallpaper")
        #expect(start.isEnabled && !remove.isEnabled)

        recorder.state.canRemove = true
        recorder.state.canStart = false
        recorder.state.playbackTitle = "Resume"
        for _ in 0..<5 { changes.send(()) }
        try await settle()
        #expect(recorder.stateReads == 2, "A burst of changes updates the open menu once")
        #expect(statusMenu.menu.items.elementsEqual(items, by: ===), "The open menu is updated in place")
        #expect(!start.isEnabled && remove.isEnabled && playback.title == "Resume")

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
        for action in [AuraFlowStatusMenuAction.start, .lock, .togglePlayback, .remove, .chooseVideo, .catalog, .terminal] {
            statusMenu.choose(action)
        }
        statusMenu.choose(.openWindow)
        #expect(recorder.performed == [.openWindow])

        recorder.now += 0.4
        statusMenu.choose(.lock)
        statusMenu.choose(.quit)
        #expect(recorder.performed == [.openWindow, .lock, .quit])
    }

    @Test func everyItemRunsItsOwnAction() throws {
        let recorder = Recorder()
        recorder.state.canLock = true
        recorder.state.canRemove = true
        let statusMenu = makeMenu(recorder)
        open(statusMenu)
        recorder.now += 1

        // What AppKit does when an item is clicked: send its action to its target.
        func click(_ item: NSMenuItem) {
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }
        let menu = statusMenu.menu
        for item in menu.items where !item.isSeparatorItem && item.submenu == nil { click(item) }
        let submenu = try #require(menu.items.first { $0.submenu != nil }?.submenu)
        click(submenu.items[0])
        #expect(recorder.performed == [.openWindow, .start, .lock, .togglePlayback, .remove, .catalog, .terminal, .quit, .chooseVideo])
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
