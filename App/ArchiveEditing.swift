import Foundation

/// Changing an archive in place (Add, Delete, Rename, New Folder) with 7zz `a` / `d` / `rn`.
/// No UI here. Verified against 7-Zip 26.06:
/// - 7zz writes the updated archive as a new file and swaps it in, so a hard link to the old
///   file keeps the previous version intact. That's how Undo works (`ArchiveVersions`).
/// - The new file loses the old one's Finder tags (extended attributes) and permissions, so
///   `copyMetadata` puts them back.
/// - Renaming or deleting a folder includes everything inside it, even in zips that don't
///   store folder entries.
/// - Deleting from a 7z with encrypted file names makes the names readable unless `-mhe=on` is
///   passed again. Zip keeps AES by itself.
enum ArchiveEditing {
    /// UserDefaults: true after "Don't ask again" when dragging files into an archive window.
    /// Settings ▸ General turns the question back on.
    static let skipDropConfirmationKey = "skipDropIntoArchiveConfirmation"

    /// Archive types 7zz can update (the "Type" 7zz reports).
    static let editableTypes: Set<String> = ["7z", "zip", "tar"]

    /// Why the archive can't be changed, or nil if it can.
    static func readOnlyReason(archive: URL, catalog: ArchiveCatalog, isNested: Bool) -> String? {
        if isNested {
            return "Archives opened from inside another archive can't be changed."
        }
        if ArchiveTypes.isTarball(archive) {
            return "Compressed tar archives (.\(archive.pathExtension)) can't be changed. DigitZip can change 7z, zip and tar archives."
        }
        let type = catalog.archiveProperty("Type") ?? ""
        if type == "Split" {
            return "Archives split into parts can't be changed."
        }
        guard editableTypes.contains(type.lowercased()) else {
            return "\(type.isEmpty ? "This kind of archive" : "\(type) archives") can't be changed. DigitZip can change 7z, zip and tar archives."
        }
        let fileManager = FileManager.default
        if !fileManager.isWritableFile(atPath: archive.path)
            || !fileManager.isWritableFile(atPath: archive.deletingLastPathComponent().path) {
            return "You don't have permission to change “\(archive.lastPathComponent)”."
        }
        return nil
    }

    /// Solid blocks at least this big (on average) get a warning before deleting or replacing.
    /// 7-Zip's default settings make blocks of up to 2–4 GB, so a 1 GB archive is often one block.
    static let largeSolidBlockSize: UInt64 = 512_000_000

    /// The archive's size if it's a 7z with large solid blocks, else nil. Deleting or replacing
    /// a file in one means decompressing and recompressing its whole block: measured at about
    /// 16 MB/s on an M-series Mac (a 300 MB block took 4.7 s), so a minute or more for a few GB.
    /// Renaming and adding only copy the existing data, at disk speed.
    static func largeSolidSize(archive: URL, catalog: ArchiveCatalog) -> UInt64? {
        guard catalog.archiveProperty("Type") == "7z", catalog.archiveProperty("Solid") == "+" else { return nil }
        let size = catalog.archiveProperty("Physical Size").flatMap { UInt64($0) } ?? identity(of: archive)?.size ?? 0
        let blocks = max(catalog.archiveProperty("Blocks").flatMap { UInt64($0) } ?? 1, 1)
        return size / blocks >= largeSolidBlockSize ? size : nil
    }

    /// Space free on the archive's volume. 7zz writes the new archive beside the old one before
    /// swapping it in, so a change needs about the archive's size.
    static func freeSpace(near archive: URL) -> UInt64? {
        let values = try? archive.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage.map { UInt64(max($0, 0)) }
    }

    struct Options {
        /// The archive's password, if it has one. Never the "no password" placeholder: given to
        /// `a`, that would encrypt the new files with it.
        var password: String?
        /// The archive is a 7z with encrypted file names: keep them encrypted.
        var keepNamesEncrypted: Bool

        var switches: [String] {
            var switches = ["-y", "-bd"]
            if let password { switches.append("-p\(password)") }
            if keepNamesEncrypted { switches.append("-mhe=on") }
            return switches
        }
    }

    /// `-spd` takes names literally, so a file called "*.txt" doesn't match every .txt file.
    static func delete(_ archive: URL, paths: [String], options: Options) -> [String] {
        ["d", "-spd"] + options.switches + ["--", archive.path] + paths
    }

    static func rename(_ archive: URL, from oldPath: String, to newPath: String, options: Options) -> [String] {
        ["rn", "-spd"] + options.switches + ["--", archive.path, oldPath, newPath]
    }

    /// Adds everything in the staging folder (`AddStage`), run with the stage as the working
    /// directory. Adding "." keeps names literal without `-spd`, which would also turn off the
    /// junk exclusions.
    static func add(_ archive: URL, options: Options) -> [String] {
        ["a"] + options.switches + ["-xr!.DS_Store", "-xr!._*", "-xr!__MACOSX", "--", archive.path, "."]
    }

    /// "New Folder", "New Folder 2"… or "photo.jpg", "photo 2.jpg"…: the first not in `taken`.
    static func uniqueName(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var number = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            if !taken.contains(candidate) { return candidate }
            number += 1
        }
    }

    /// Whether `name` can be a file or folder name inside an archive. Returns the problem, if any.
    static func problem(withName name: String) -> String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "The name can't be empty." }
        if name.contains("/") { return "Names can't contain “/”." }
        if name == "." || name == ".." { return "“\(name)” can't be used as a name." }
        return nil
    }

    // MARK: Files on disk

    /// What's at a path: changes when the file is replaced or modified.
    struct FileIdentity: Equatable {
        let inode: UInt64
        let modified: Date?
        let size: UInt64
    }

    static func identity(of url: URL) -> FileIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        return FileIdentity(inode: inode, modified: attributes[.modificationDate] as? Date,
                            size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0)
    }

    /// Copies Finder tags and other extended attributes, ACLs and permissions from the old
    /// version of the archive to the new one 7zz wrote.
    static func copyMetadata(from old: URL, to new: URL) {
        if copyfile(old.path, new.path, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL)) != 0 {
            log.error("copyfile metadata failed: \(errno)")
        }
        if let permissions = try? FileManager.default.attributesOfItem(atPath: old.path)[.posixPermissions] {
            try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: new.path)
        }
    }
}

/// A temporary folder laid out like the inside of the archive, holding what's being added:
/// `destination/name` is a symbolic link to each item (7zz follows it and stores the real
/// file or folder), or an empty folder for New Folder.
struct AddStage {
    let root: URL

    /// `items`: the file or folder to add (nil for a new empty folder) and its name in the archive.
    init(in parent: URL, destination: String, items: [(source: URL?, name: String)]) throws {
        root = parent.appendingPathComponent("add-\(UUID().uuidString)", isDirectory: true)
        let folder = destination.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1), isDirectory: true) }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        for item in items {
            let target = folder.appendingPathComponent(item.name)
            if let source = item.source {
                try fileManager.createSymbolicLink(at: target, withDestinationURL: source)
            } else {
                try fileManager.createDirectory(at: target, withIntermediateDirectories: false)
            }
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Earlier versions of one archive, kept for Undo until its window closes: hard links to the
/// files 7zz replaced, so they take no extra space until the archive changes again.
@MainActor
final class ArchiveVersions {
    private let archive: URL
    private let temporaryFolder: URL
    private var kept: Set<URL> = []

    init(archive: URL, temporaryRoot: URL) {
        self.archive = archive
        temporaryFolder = temporaryRoot.appendingPathComponent("versions", isDirectory: true)
    }

    /// Hard-links the archive as it is now and returns the link.
    func keepCurrent() throws -> URL {
        let fileManager = FileManager.default
        let name = "\(UUID().uuidString).\(archive.pathExtension)"
        do {
            try fileManager.createDirectory(at: temporaryFolder, withIntermediateDirectories: true)
            let link = temporaryFolder.appendingPathComponent(name)
            try fileManager.linkItem(at: archive, to: link)
            kept.insert(link)
            return link
        } catch {
            // Hard links can't cross volumes (an archive on an external drive): keep it as a
            // hidden file next to the archive instead.
            let link = archive.deletingLastPathComponent().appendingPathComponent(".DigitZip-undo-\(name)")
            try fileManager.linkItem(at: archive, to: link)
            kept.insert(link)
            return link
        }
    }

    /// Puts a kept version back in place of the archive (an atomic rename).
    func restore(_ version: URL) throws {
        guard rename(version.path, archive.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)])
        }
        kept.remove(version)
    }

    func discard(_ version: URL) {
        try? FileManager.default.removeItem(at: version)
        kept.remove(version)
    }

    func discardAll() {
        kept.forEach { try? FileManager.default.removeItem(at: $0) }
        kept.removeAll()
    }
}
