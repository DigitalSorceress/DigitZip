import AppKit
import UniformTypeIdentifiers

/// Settings ▸ Archives ▸ "When you double-click an archive" (also Finder ▸ Open With ▸ DigitZip,
/// and archives dropped on the app).
enum DoubleClickAction: String, CaseIterable, Identifiable {
    case open
    case extractToFolder
    case extractHere

    static let defaultsKey = "doubleClickAction"

    static var current: DoubleClickAction {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(DoubleClickAction.init) ?? .open
    }

    var id: Self { self }

    var label: String {
        switch self {
        case .open: "Open in DigitZip"
        case .extractToFolder: "Extract to “name/” (like Archive Utility)"
        case .extractHere: "Extract Here"
        }
    }
}

/// One row of Settings ▸ Archives ▸ default apps: a format and the file types that make it up.
/// The identifiers must match CFBundleDocumentTypes / UTImportedTypeDeclarations in project.yml.
struct ArchiveFileFormat: Identifiable {
    let name: String
    let extensions: String
    let typeIdentifiers: [String]

    var id: String { name }
    var types: [UTType] { typeIdentifiers.compactMap { UTType($0) } }

    static let all: [ArchiveFileFormat] = [
        .init(name: "Zip", extensions: ".zip", typeIdentifiers: ["public.zip-archive"]),
        .init(name: "7z", extensions: ".7z", typeIdentifiers: ["org.7-zip.7-zip-archive"]),
        .init(name: "RAR", extensions: ".rar", typeIdentifiers: ["com.rarlab.rar-archive"]),
        .init(name: "Tar", extensions: ".tar", typeIdentifiers: ["public.tar-archive"]),
        .init(name: "Gzip", extensions: ".gz, .tgz, .tar.gz",
              typeIdentifiers: ["org.gnu.gnu-zip-archive", "org.gnu.gnu-zip-tar-archive"]),
        .init(name: "Bzip2", extensions: ".bz2, .tbz, .tar.bz2",
              typeIdentifiers: ["public.bzip2-archive", "public.tar-bzip2-archive"]),
        .init(name: "XZ", extensions: ".xz, .txz, .tar.xz",
              typeIdentifiers: ["org.tukaani.xz-archive", "org.tukaani.tar-xz-archive"]),
        .init(name: "Zstandard", extensions: ".zst, .tzst, .tar.zst",
              typeIdentifiers: ["com.digitalsorceress.digitzip.zstd-archive",
                                "com.digitalsorceress.digitzip.tar-zstd-archive"]),
        .init(name: "Lzip, LZMA, Z", extensions: ".lz, .lzma, .z",
              typeIdentifiers: ["com.digitalsorceress.digitzip.lzip-archive",
                                "com.digitalsorceress.digitzip.lzma-archive", "public.z-archive"]),
        .init(name: "Older formats", extensions: ".arj, .lzh, .cab, .cpio",
              typeIdentifiers: ["com.digitalsorceress.digitzip.arj-archive",
                                "com.digitalsorceress.digitzip.lzh-archive",
                                "com.microsoft.cab", "public.cpio-archive"]),
        .init(name: "Split archives", extensions: ".001",
              typeIdentifiers: ["com.digitalsorceress.digitzip.split-archive"]),
        .init(name: "Windows images", extensions: ".wim",
              typeIdentifiers: ["com.digitalsorceress.digitzip.wim-image"]),
        .init(name: "Packages", extensions: ".rpm, .deb, .apk",
              typeIdentifiers: ["com.digitalsorceress.digitzip.rpm-package",
                                "com.digitalsorceress.digitzip.deb-package",
                                "com.digitalsorceress.digitzip.apk-package"]),
    ]
}

/// Reads and changes which app opens each archive format.
@MainActor
final class FileAssociationsModel: ObservableObject {
    struct Row: Identifiable {
        let format: ArchiveFileFormat
        /// The app that opens it now, e.g. "Archive Utility" (several if its types disagree).
        let currentApp: String
        let usesDigitZip: Bool
        /// Another app that can open it, to hand it back to when DigitZip is turned off.
        let alternative: URL?

        var id: String { format.id }
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var isChanging = false
    @Published var lastError: String?

    private let bundleID = Bundle.main.bundleIdentifier ?? "com.digitalsorceress.DigitZip"

    init() {
        refresh()
    }

    func refresh() {
        rows = ArchiveFileFormat.all.map { format in
            let handlers = format.types.map { NSWorkspace.shared.urlForApplication(toOpen: $0) }
            let names = handlers.map { $0.map(Self.appName) ?? "None" }
            let usesDigitZip = !handlers.isEmpty && handlers.allSatisfy { $0.map(isDigitZip) ?? false }
            return Row(format: format,
                       currentApp: Array(NSOrderedSet(array: names)).compactMap { $0 as? String }.joined(separator: ", "),
                       usesDigitZip: usesDigitZip,
                       alternative: alternative(for: format))
        }
    }

    /// Makes DigitZip (or the best other app) the default for a format.
    func set(_ format: ArchiveFileFormat, useDigitZip: Bool) async {
        let app = useDigitZip ? Bundle.main.bundleURL : alternative(for: format)
        guard let app else { return }
        isChanging = true
        defer { isChanging = false; refresh() }
        // macOS asks the user to confirm each change, so skip types that are already right.
        for type in format.types where (NSWorkspace.shared.urlForApplication(toOpen: type).map(isDigitZip) ?? false) != useDigitZip {
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
            } catch {
                lastError = "Couldn't change the app for \(format.name) files: \(error.localizedDescription)"
                log.error("setDefaultApplication \(type.identifier, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return
            }
        }
    }

    func setAll(useDigitZip: Bool) async {
        for row in rows where row.usesDigitZip != useDigitZip {
            if !useDigitZip, row.alternative == nil { continue }
            await set(row.format, useDigitZip: useDigitZip)
            if lastError != nil { return }
        }
    }

    /// Archive Utility if it can open the format, otherwise any other app that can. Nil if
    /// DigitZip is the only one (then there's nothing to switch back to).
    private func alternative(for format: ArchiveFileFormat) -> URL? {
        var candidates: [URL] = []
        for type in format.types {
            candidates += NSWorkspace.shared.urlsForApplications(toOpen: type).filter { !isDigitZip($0) }
        }
        return candidates.first { Bundle(url: $0)?.bundleIdentifier == "com.apple.archiveutility" } ?? candidates.first
    }

    private func isDigitZip(_ app: URL) -> Bool {
        Bundle(url: app)?.bundleIdentifier == bundleID
    }

    private static func appName(_ app: URL) -> String {
        FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }
}
