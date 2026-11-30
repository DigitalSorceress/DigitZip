import AppKit

/// Action names the browser responds to. Menu items send them to the first responder, so
/// they work in whichever browser window is in front and are grayed out when none is.
@MainActor @objc protocol ArchiveBrowserActions {
    func openItems(_ sender: Any?)
    func openInside(_ sender: Any?)
    func toggleQuickLook(_ sender: Any?)
    func copyTo(_ sender: Any?)
    func extractAll(_ sender: Any?)
    func testArchive(_ sender: Any?)
    func showProperties(_ sender: Any?)
    func invertSelection(_ sender: Any?)
    func sortBy(_ sender: Any?)
    func toggleFlatView(_ sender: Any?)
    func goBack(_ sender: Any?)
    func goForward(_ sender: Any?)
    func goUp(_ sender: Any?)
    func goToRoot(_ sender: Any?)
    func refresh(_ sender: Any?)
    func addFiles(_ sender: Any?)
    func deleteItems(_ sender: Any?)
    func renameItem(_ sender: Any?)
    func newFolder(_ sender: Any?)
    func toggleReadOnly(_ sender: Any?)
}

/// Keyboard keys as menu key equivalents.
enum MenuKey {
    static let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
    static let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
    static let backspace = String(UnicodeScalar(NSBackspaceCharacter)!)
    static let f2 = String(UnicodeScalar(NSF2FunctionKey)!)
    static let returnKey = "\r"
    static let space = " "
}

/// View ▸ Sort By choices (the menu item's tag).
enum BrowserSort: Int, CaseIterable {
    case name, type, date, size, unsorted

    var title: String {
        switch self {
        case .name: "Name"
        case .type: "Type"
        case .date: "Date"
        case .size: "Size"
        case .unsorted: "Unsorted"
        }
    }

    /// The sort key it puts on the table (nil = archive order).
    var key: String? {
        switch self {
        case .name: "name"
        case .type: "type"
        case .date: "modified"
        case .size: "size"
        case .unsorted: nil
        }
    }
}

/// The menu bar, shown while an archive browser makes DigitZip a regular app. It's also
/// installed while DigitZip runs in the background, so Edit shortcuts (⌘C, ⌘V) work in dialogs.
@MainActor
enum MainMenu {
    static func build(style: MenuStyle) -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu(style: style)))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(viewMenu()))
        let window = windowMenu()
        main.addItem(submenu(window))
        NSApp.windowsMenu = window
        return main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func item(_ title: String, _ action: Selector?, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.tag = tag
        return item
    }

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "DigitZip")
        menu.addItem(item("About DigitZip", #selector(AppDelegate.showAboutFromMenu(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(AppDelegate.showSettingsFromMenu(_:)), ","))
        menu.addItem(.separator())
        menu.addItem(item("Hide DigitZip", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Quit DigitZip", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func fileMenu(style: MenuStyle) -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(item("Open", #selector(ArchiveBrowserActions.openItems(_:)), MenuKey.down))
        menu.addItem(item("Open Inside", #selector(ArchiveBrowserActions.openInside(_:)), MenuKey.down, [.command, .option]))
        menu.addItem(item(style.view, #selector(ArchiveBrowserActions.toggleQuickLook(_:)), "y"))
        menu.addItem(.separator())
        menu.addItem(item("Add…", #selector(ArchiveBrowserActions.addFiles(_:))))
        menu.addItem(item(style.copyTo, #selector(ArchiveBrowserActions.copyTo(_:)), "e", [.command, .shift]))
        menu.addItem(item("Extract All…", #selector(ArchiveBrowserActions.extractAll(_:))))
        menu.addItem(item("Test Archive", #selector(ArchiveBrowserActions.testArchive(_:)), "t"))
        menu.addItem(.separator())
        menu.addItem(item("Rename", #selector(ArchiveBrowserActions.renameItem(_:)), MenuKey.f2, []))
        menu.addItem(item("Delete", #selector(ArchiveBrowserActions.deleteItems(_:)), MenuKey.backspace))
        menu.addItem(item("New Folder", #selector(ArchiveBrowserActions.newFolder(_:)), "n", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Read-only", #selector(ArchiveBrowserActions.toggleReadOnly(_:))))
        menu.addItem(.separator())
        menu.addItem(item(style.properties, #selector(ArchiveBrowserActions.showProperties(_:)), "i"))
        menu.addItem(.separator())
        menu.addItem(item("Close Window", #selector(NSWindow.performClose(_:)), "w"))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(item("Undo", Selector(("undo:")), "z"))
        menu.addItem(item("Redo", Selector(("redo:")), "z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        menu.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        menu.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        menu.addItem(.separator())
        menu.addItem(item("Select All", #selector(NSResponder.selectAll(_:)), "a"))
        menu.addItem(item("Deselect All", #selector(NSTableView.deselectAll(_:)), "a", [.command, .option]))
        menu.addItem(item("Invert Selection", #selector(ArchiveBrowserActions.invertSelection(_:)), "i", [.command, .shift]))
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        let sortMenu = NSMenu(title: "Sort By")
        for sort in BrowserSort.allCases {
            sortMenu.addItem(item(sort.title, #selector(ArchiveBrowserActions.sortBy(_:)), tag: sort.rawValue))
        }
        menu.addItem(submenu(sortMenu))
        menu.addItem(item("Flat View", #selector(ArchiveBrowserActions.toggleFlatView(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Back", #selector(ArchiveBrowserActions.goBack(_:)), "["))
        menu.addItem(item("Forward", #selector(ArchiveBrowserActions.goForward(_:)), "]"))
        menu.addItem(item("Up One Level", #selector(ArchiveBrowserActions.goUp(_:)), MenuKey.up))
        menu.addItem(item("Open Root Folder", #selector(ArchiveBrowserActions.goToRoot(_:)), MenuKey.up, [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Refresh", #selector(ArchiveBrowserActions.refresh(_:)), "r"))
        menu.addItem(.separator())
        menu.addItem(item("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option]))
        menu.addItem(item("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:))))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }
}
