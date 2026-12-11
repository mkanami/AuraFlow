import AppKit
import Testing
@testable import WallpaperControlApp

/// The menus are built but never installed, so the test process's application keeps its own.
@Suite @MainActor
struct AuraFlowMainMenuTests {
    private let mainMenu = AuraFlowMainMenu()
    private var items: [NSMenuItem] { mainMenu.menu.items.flatMap { $0.submenu?.items ?? [] } }

    private func shortcut(_ title: String) -> String? {
        guard let item = items.first(where: { $0.title == title }) else { return nil }
        let mask = item.keyEquivalentModifierMask
        let modifiers = [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .filter { mask.contains($0.0) }.map(\.1).joined()
        return item.keyEquivalent.isEmpty ? "" : modifiers + item.keyEquivalent
    }

    private func action(_ title: String) -> Selector? { items.first { $0.title == title }?.action }

    @Test func theMenuBarHasTheMenusAuraFlowHadUnderSwiftUI() {
        #expect(mainMenu.menu.items.map(\.title) == ["AuraFlow", "Edit", "View", "Window", "Help"])
        #expect(mainMenu.menu.items[0].submenu?.items.map(\.title) == ["About AuraFlow", "", "Services", "",
            "Hide AuraFlow", "Hide Others", "Show All", "", "Quit AuraFlow"])
        #expect(mainMenu.menu.items[1].submenu?.items.map(\.title) == ["Undo", "Redo", "", "Cut", "Copy", "Paste",
            "Delete", "Select All"])
        #expect(mainMenu.menu.items[3].submenu?.items.map(\.title) == ["Close", "Minimize", "Zoom", "",
            "Bring All to Front"])
        #expect(mainMenu.menu.items[4].submenu?.items.map(\.title) == ["AuraFlow Help"])
    }

    @Test func theUsualShortcutsWork() {
        let expected: [(String, String, Selector)] = [
            ("Hide AuraFlow", "⌘h", #selector(NSApplication.hide(_:))),
            ("Hide Others", "⌥⌘h", #selector(NSApplication.hideOtherApplications(_:))),
            ("Quit AuraFlow", "⌘q", #selector(NSApplication.terminate(_:))),
            ("Undo", "⌘z", Selector(("undo:"))),
            ("Redo", "⇧⌘z", Selector(("redo:"))),
            ("Cut", "⌘x", #selector(NSText.cut(_:))),
            ("Copy", "⌘c", #selector(NSText.copy(_:))),
            ("Paste", "⌘v", #selector(NSText.paste(_:))),
            ("Select All", "⌘a", #selector(NSText.selectAll(_:))),
            ("Enter Full Screen", "⌃⌘f", #selector(NSWindow.toggleFullScreen(_:))),
            ("Close", "⌘w", #selector(NSWindow.performClose(_:))),
            ("Minimize", "⌘m", #selector(NSWindow.performMiniaturize(_:))),
            ("AuraFlow Help", "⌘?", #selector(NSApplication.showHelp(_:))),
        ]
        for (title, keys, selector) in expected {
            #expect(shortcut(title) == keys, "\(title)")
            #expect(action(title) == selector, "\(title)")
        }
    }

    @Test func thereIsNoSettingsWindowOrNewWindowToOpen() {
        #expect(!items.contains { $0.title.localizedCaseInsensitiveContains("Settings") })
        #expect(!items.contains { $0.title.hasPrefix("New") })
        #expect(!items.contains { $0.keyEquivalent == "," || $0.keyEquivalent == "n" })
    }

    @Test func macOSFindsTheMenusItFillsIn() {
        let appMenu = mainMenu.menu.items[0].submenu
        #expect(appMenu?.items.first { $0.title == "Services" }?.submenu === mainMenu.services)
        #expect(mainMenu.menu.items[3].submenu === mainMenu.windows)
        #expect(mainMenu.menu.items[4].submenu === mainMenu.help)
    }
}
