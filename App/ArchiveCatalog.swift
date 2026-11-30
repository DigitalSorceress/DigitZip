import Foundation

/// One file or folder inside an archive, as listed by `7zz l -slt`.
/// Folders that the archive doesn't list itself (common in zips) are created as needed.
final class ArchiveNode {
    let name: String
    /// Full path inside the archive, "/"-separated, e.g. "docs/readme.txt". Empty for the root.
    let path: String
    private(set) var isFolder: Bool
    /// The raw `Key = Value` fields 7zz printed for this entry ("Size", "CRC", "Method"…).
    /// Empty for folders the archive doesn't list.
    private(set) var properties: [String: String] = [:]
    /// Position in the archive's own listing, for "Unsorted".
    private(set) var order: Int
    private(set) var children: [ArchiveNode] = []
    private(set) weak var parent: ArchiveNode?

    // Totals, filled in by `ArchiveCatalog` once every entry is known. For folders they
    // cover everything inside (like 7-Zip's Size column for folders).
    private(set) var size: UInt64?
    private(set) var packedSize: UInt64?
    private(set) var fileCount = 0
    private(set) var folderCount = 0

    init(name: String, path: String, isFolder: Bool, order: Int, parent: ArchiveNode?) {
        self.name = name
        self.path = path
        self.isFolder = isFolder
        self.order = order
        self.parent = parent
    }

    var modified: Date? { properties["Modified"].flatMap(ArchiveCatalog.parseDate) }
    var isEncrypted: Bool { properties["Encrypted"] == "+" }
    var fileExtension: String { (name as NSString).pathExtension.lowercased() }
    /// The folder this item is in, e.g. "docs/drafts" (empty at the top level).
    var parentPath: String { parent?.path ?? "" }

    /// Whether this looks like an archive DigitZip can browse into (Open Inside).
    var isArchive: Bool { !isFolder && ArchiveTypes.isArchive(URL(fileURLWithPath: name)) }

    fileprivate func child(named name: String) -> ArchiveNode? {
        children.first { $0.name == name }
    }

    fileprivate func add(_ child: ArchiveNode) {
        children.append(child)
    }

    fileprivate func absorb(properties: [String: String], isFolder: Bool, order: Int) {
        self.properties = properties
        self.isFolder = self.isFolder || isFolder
        self.order = order
    }

    /// Fills in sizes and counts from the bottom up.
    fileprivate func computeTotals() {
        guard isFolder else {
            size = properties["Size"].flatMap { UInt64($0) }
            packedSize = properties["Packed Size"].flatMap { UInt64($0) }
            return
        }
        var size: UInt64 = 0, packed: UInt64 = 0
        var knowsSize = false, knowsPacked = false
        fileCount = 0
        folderCount = 0
        for child in children {
            child.computeTotals()
            if let childSize = child.size { size += childSize; knowsSize = true }
            if let childPacked = child.packedSize { packed += childPacked; knowsPacked = true }
            if child.isFolder {
                folderCount += 1 + child.folderCount
                fileCount += child.fileCount
            } else {
                fileCount += 1
            }
        }
        self.size = knowsSize || children.isEmpty ? size : nil
        self.packedSize = knowsPacked || children.isEmpty ? packed : nil
    }
}

/// The parsed output of `7zz l -slt`: a tree of files and folders, plus the archive's own
/// properties (type, physical size, warnings…).
struct ArchiveCatalog {
    let root: ArchiveNode
    /// Every file (not folder), in the archive's order: used by Flat View.
    let allFiles: [ArchiveNode]
    /// The archive-level fields in 7zz's order, e.g. ("Type", "zip"), ("Physical Size", "536").
    /// Warnings and errors 7zz reports while opening appear as "Warnings" / "Errors".
    let archiveProperties: [(key: String, value: String)]
    /// Every per-entry field this archive type reports, in 7zz's order. Decides which
    /// columns are offered.
    let entryKeys: [String]

    var hasEncryptedEntries: Bool { allFiles.contains(where: \.isEncrypted) }

    func archiveProperty(_ key: String) -> String? {
        archiveProperties.first { $0.key == key }?.value
    }

    /// Finds a folder by its path inside the archive ("" is the root).
    func folder(at path: String) -> ArchiveNode? {
        var node = root
        for component in path.split(separator: "/") {
            guard let next = node.child(named: String(component)), next.isFolder else { return nil }
            node = next
        }
        return node
    }

    func node(at path: String) -> ArchiveNode? {
        var node = root
        for component in path.split(separator: "/") {
            guard let next = node.child(named: String(component)) else { return nil }
            node = next
        }
        return node
    }

    // MARK: Parsing

    init(parsing text: String) {
        let root = ArchiveNode(name: "", path: "", isFolder: true, order: -1, parent: nil)
        var header: [(key: String, value: String)] = []
        var entryKeys: [String] = []
        var seenKeys: Set<String> = []
        var entries: [[String: String]] = []

        enum Section { case preamble, header, entries }
        var section = Section.preamble
        var current: [String: String] = [:]
        var messageKey: String? // collecting lines after "WARNINGS:" / "ERRORS:"

        func finishEntry() {
            if !current.isEmpty { entries.append(current) }
            current = [:]
        }

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            switch section {
            case .preamble:
                if line == "--" { section = .header }
            case .header:
                if line == "----------" {
                    section = .entries
                } else if line == "WARNINGS:" || line == "ERRORS:" {
                    messageKey = line == "WARNINGS:" ? "Warnings" : "Errors"
                } else if let (key, value) = Self.keyValue(line) {
                    messageKey = nil
                    header.append((key, value))
                } else if let messageKey, !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    if let index = header.firstIndex(where: { $0.key == messageKey }) {
                        header[index].value += "\n" + line
                    } else {
                        header.append((messageKey, line))
                    }
                }
            case .entries:
                if line.isEmpty {
                    finishEntry()
                } else if let (key, value) = Self.keyValue(line) {
                    current[key] = value
                    if seenKeys.insert(key).inserted { entryKeys.append(key) }
                }
            }
        }
        finishEntry()

        // Build the tree.
        var allFiles: [ArchiveNode] = []
        for (order, entry) in entries.enumerated() {
            guard let path = entry["Path"] else { continue }
            let components = path.split(separator: "/").map(String.init).filter { $0 != "." && !$0.isEmpty }
            guard let leafName = components.last else { continue }
            let isFolder = entry["Folder"] == "+" || entry["Attributes"]?.hasPrefix("D") == true

            var parent = root
            var parentPath = ""
            for component in components.dropLast() {
                parentPath = parentPath.isEmpty ? component : parentPath + "/" + component
                if let existing = parent.child(named: component), existing.isFolder {
                    parent = existing
                } else {
                    let folder = ArchiveNode(name: component, path: parentPath, isFolder: true, order: order, parent: parent)
                    parent.add(folder)
                    parent = folder
                }
            }
            let leafPath = parentPath.isEmpty ? leafName : parentPath + "/" + leafName
            if isFolder, let existing = parent.child(named: leafName), existing.isFolder {
                existing.absorb(properties: entry, isFolder: true, order: order)
            } else {
                let node = ArchiveNode(name: leafName, path: leafPath, isFolder: isFolder, order: order, parent: parent)
                node.absorb(properties: entry, isFolder: isFolder, order: order)
                parent.add(node)
                if !isFolder { allFiles.append(node) }
            }
        }
        root.computeTotals()

        self.root = root
        self.allFiles = allFiles
        self.archiveProperties = header
        self.entryKeys = entryKeys
    }

    /// "Size = 3" → ("Size", "3"); "Created = " → ("Created", "").
    private static func keyValue(_ line: String) -> (String, String)? {
        if let range = line.range(of: " = ") {
            return (String(line[..<range.lowerBound]), String(line[range.upperBound...]))
        }
        if line.hasSuffix(" ="), !line.hasPrefix(" ") {
            return (String(line.dropLast(2)), "")
        }
        return nil
    }

    private static let dateParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current // 7zz prints local times
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    /// "2026-11-28 10:17:28.5968443" → Date (fractions of a second are dropped).
    static func parseDate(_ text: String) -> Date? {
        guard text.count >= 19 else { return nil }
        return dateParser.date(from: String(text.prefix(19)))
    }
}

/// The 7zz command lines for reading an archive. Tarballs (.tar.gz…) run as two stages: the
/// outer compression is unpacked to a pipe and the tar inside is read from it, so the browser
/// shows the files rather than a single .tar.
enum ArchiveCommands {
    static func passwordSwitch(_ password: String?) -> String {
        password.map { "-p\($0)" } ?? SevenZip.noPassword
    }

    static func list(_ archive: URL, password: String?) -> [[String]] {
        if ArchiveTypes.isTarball(archive) {
            return [["x", "-so", "-bd", passwordSwitch(password), "--", archive.path],
                    ["l", "-si", "-ttar", "-slt"]]
        }
        return [["l", "-slt", passwordSwitch(password), "--", archive.path]]
    }

    /// Extracts `paths` (full paths inside the archive; empty = everything) into `folder`,
    /// keeping their folder structure. `-spd` makes 7zz take names literally, so a file
    /// called "*.txt" doesn't act as a wildcard.
    static func extract(_ archive: URL, paths: [String], into folder: URL, password: String?) -> [[String]] {
        let options = ["-o\(folder.path)", "-y", "-bd", "-spd"]
        if ArchiveTypes.isTarball(archive) {
            return [["x", "-so", "-bd", passwordSwitch(password), "--", archive.path],
                    ["x", "-si", "-ttar"] + options + ["--"] + paths]
        }
        return [["x", passwordSwitch(password)] + options + ["--", archive.path] + paths]
    }

    static func test(_ archive: URL, password: String?) -> [[String]] {
        if ArchiveTypes.isTarball(archive) {
            return [["x", "-so", "-bd", passwordSwitch(password), "--", archive.path],
                    ["t", "-si", "-ttar", "-bd"]]
        }
        return [["t", "-bd", passwordSwitch(password), "--", archive.path]]
    }
}
