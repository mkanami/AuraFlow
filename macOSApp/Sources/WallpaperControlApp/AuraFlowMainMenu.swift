import AppKit

/// AuraFlow's menus in the menu bar, the ones SwiftUI built before: the app,
/// Edit, View, Window and Help menus. macOS adds its own items to them, such as
/// Services, Emoji & Symbols, window tiling and the list of open windows.
@MainActor
struct AuraFlowMainMenu {
    let menu: NSMenu
    let services: NSMenu
    let windows: NSMenu
    let help: NSMenu

    init(appName: String = "AuraFlow") {
        let app = NSMenu(title: appName)
        services = NSMenu(title: "Services")
        app.addItem(Self.item("About \(appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        app.addItem(.separator())
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        app.addItem(servicesItem)
        app.addItem(.separator())
        app.addItem(Self.item("Hide \(appName)", #selector(NSApplication.hide(_:)), "h"))
        app.addItem(Self.item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        app.addItem(Self.item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        app.addItem(.separator())
        app.addItem(Self.item("Quit \(appName)", #selector(NSApplication.terminate(_:)), "q"))

        let edit = NSMenu(title: "Edit")
        edit.addItem(Self.item("Undo", Selector(("undo:")), "z"))
        edit.addItem(Self.item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        edit.addItem(.separator())
        edit.addItem(Self.item("Cut", #selector(NSText.cut(_:)), "x"))
        edit.addItem(Self.item("Copy", #selector(NSText.copy(_:)), "c"))
        edit.addItem(Self.item("Paste", #selector(NSText.paste(_:)), "v"))
        edit.addItem(Self.item("Delete", #selector(NSText.delete(_:))))
        edit.addItem(Self.item("Select All", #selector(NSText.selectAll(_:)), "a"))

        let view = NSMenu(title: "View")
        view.addItem(Self.item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]))

        windows = NSMenu(title: "Window")
        windows.addItem(Self.item("Close", #selector(NSWindow.performClose(_:)), "w"))
        windows.addItem(Self.item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        windows.addItem(Self.item("Zoom", #selector(NSWindow.performZoom(_:))))
        windows.addItem(.separator())
        windows.addItem(Self.item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))

        help = NSMenu(title: "Help")
        help.addItem(Self.item("\(appName) Help", #selector(NSApplication.showHelp(_:)), "?"))

        menu = NSMenu(title: "Main Menu")
        for submenu in [app, edit, view, windows, help] {
            let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            menu.addItem(item)
        }
    }

    /// Makes these the application's menus. Tests leave the application alone.
    func install(in application: NSApplication) {
        application.mainMenu = menu
        application.servicesMenu = services
        application.windowsMenu = windows
        application.helpMenu = help
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
