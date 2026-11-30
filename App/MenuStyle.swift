import Foundation

/// Settings ▸ Menu style: 7-Zip wording for people coming from Windows, or macOS wording.
/// Only labels and the look of the right-click menu change; shortcuts are the same in both.
enum MenuStyle: String, CaseIterable, Identifiable {
    case sevenZip
    case macOS

    static let defaultsKey = "menuStyle"

    static var current: MenuStyle {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(MenuStyle.init) ?? .sevenZip
    }

    var id: Self { self }

    var settingsLabel: String {
        switch self {
        case .sevenZip: "7-Zip (Windows)"
        case .macOS: "macOS"
        }
    }

    var properties: String { self == .sevenZip ? "Properties" : "Get Info" }
    var copyTo: String { self == .sevenZip ? "Copy To…" : "Extract To…" }
    var view: String { self == .sevenZip ? "View" : "Quick Look" }

    /// 7-Zip shows shortcuts in its right-click menu; macOS menus usually don't.
    var showsShortcutsInContextMenu: Bool { self == .sevenZip }
    /// 7-Zip grays out items that don't apply; macOS right-click menus leave them out.
    var showsUnavailableInContextMenu: Bool { self == .sevenZip }
}
