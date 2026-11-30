import AppKit
import Quartz
import SwiftUI
import UniformTypeIdentifiers

/// "Open Archive": a window showing an archive's contents one folder at a time, like 7-Zip's
/// File Manager. Files are extracted to a private temp folder when they're opened, previewed
/// or dragged out; it's deleted when the window closes. 7z, zip and tar archives can also be
/// changed (Add, Delete, Rename, New Folder, Undo): see ArchiveBrowserEditing.swift.
@MainActor
final class ArchiveBrowserController: NSWindowController, NSWindowDelegate {
    let archive: URL
    let displayName: String
    /// For an archive opened from inside another one: the temp folder holding it.
    let ownedTemporaryFolder: URL?
    private let queue: JobQueue

    var onClose: (() -> Void)?
    /// Open Inside: (extracted archive, name to show, temp folder the new window owns).
    var onOpenNested: ((URL, String, URL) -> Void)?

    private(set) var catalog: ArchiveCatalog?
    var password: String?
    /// Listing needed the password: a 7z with encrypted file names.
    private(set) var hasEncryptedNames = false
    private(set) var currentPath = ""
    private(set) var isFlatView = false
    private(set) var rows: [ArchiveNode] = []
    private var backStack: [String] = []
    private var forwardStack: [String] = []

    let temporaryRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("DigitZip-\(UUID().uuidString)", isDirectory: true)
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var activities: [String] = []

    let tableView = BrowserTableView()
    private let pathControl = NSPathControl()
    private let statusLabel = NSTextField(labelWithString: "")
    let activityLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    /// Shown in the status bar while a change is saved, filled from 7zz's progress.
    let saveProgress = NSProgressIndicator()
    private let rowMenu = NSMenu()
    private let headerMenu = NSMenu()

    // Editing (ArchiveBrowserEditing.swift)
    /// The Read-only lock in the toolbar. Remembered for new windows.
    var isLocked = UserDefaults.standard.bool(forKey: "browserReadOnly")
    /// A change is being written: other changes, Undo and Refresh wait.
    var isSaving = false
    lazy var versions = ArchiveVersions(archive: archive, temporaryRoot: temporaryRoot)
    let editUndoManager = UndoManager()
    /// The large-solid-7z warning was shown (once per window).
    var hasWarnedAboutSize = false
    /// The archive file as this window last read or wrote it, to notice changes made elsewhere.
    var knownIdentity: ArchiveEditing.FileIdentity?

    // Quick Look
    fileprivate var quickLookURLs: [URL] = []
    fileprivate var isControllingQuickLook = false
    private var previewGeneration = 0

    init(archive: URL, displayName: String? = nil, ownedTemporaryFolder: URL? = nil, queue: JobQueue) {
        self.archive = archive
        self.displayName = displayName ?? archive.lastPathComponent
        self.ownedTemporaryFolder = ownedTemporaryFolder
        self.queue = queue
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 540),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = self.displayName
        if ownedTemporaryFolder == nil { window.representedURL = archive } // proxy icon in the title
        window.minSize = NSSize(width: 480, height: 260)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        buildWindow()
        if !window.setFrameUsingName("ArchiveBrowser") { window.center() }
        window.setFrameAutosaveName("ArchiveBrowser")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Window layout

    private func buildWindow() {
        guard let window, let content = window.contentView else { return }

        // "2": the Add, Delete and Read-only items are new, and a saved layout would hide them.
        let toolbar = NSToolbar(identifier: "ArchiveBrowser2")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        toolbar.displayMode = .iconAndLabel
        window.toolbar = toolbar
        window.toolbarStyle = .expanded

        // Path bar ("address bar") under the toolbar.
        pathControl.pathStyle = .standard
        pathControl.focusRingType = .none
        pathControl.target = self
        pathControl.action = #selector(pathClicked(_:))
        pathControl.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let pathBar = NSView()
        let pathSeparator = NSBox()
        pathSeparator.boxType = .separator

        // The list.
        tableView.browser = self
        tableView.style = .fullWidth
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        tableView.columnAutoresizingStyle = .noColumnAutoresizing // wide columns scroll sideways
        tableView.intercellSpacing = NSSize(width: 6, height: 2)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked(_:))
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)
        tableView.registerForDraggedTypes([.fileURL]) // drag in from Finder to add
        rowMenu.delegate = self
        tableView.menu = rowMenu
        headerMenu.delegate = self
        tableView.headerView?.menu = headerMenu
        let nameColumn = NSTableColumn(identifier: .init("name"))
        nameColumn.title = "Name"
        nameColumn.width = 280
        tableView.addTableColumn(nameColumn)

        let scrollView = NSScrollView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        // Status bar.
        let statusSeparator = NSBox()
        statusSeparator.boxType = .separator
        for label in [statusLabel, activityLabel] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        saveProgress.style = .bar
        saveProgress.controlSize = .small
        saveProgress.isIndeterminate = false
        saveProgress.minValue = 0
        saveProgress.maxValue = 100
        saveProgress.isHidden = true
        // Right side of the status bar: "Deleting… 42%", the progress bar (only while saving), spinner.
        let activityGroup = NSStackView(views: [activityLabel, saveProgress, spinner])
        activityGroup.orientation = .horizontal
        activityGroup.spacing = 6
        activityGroup.detachesHiddenViews = true

        for view in [pathBar, pathSeparator, scrollView, statusSeparator, statusLabel, activityGroup] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        pathControl.translatesAutoresizingMaskIntoConstraints = false
        pathBar.addSubview(pathControl)

        NSLayoutConstraint.activate([
            pathBar.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            pathBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            pathBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            pathBar.heightAnchor.constraint(equalToConstant: 28),
            pathControl.leadingAnchor.constraint(equalTo: pathBar.leadingAnchor, constant: 8),
            pathControl.trailingAnchor.constraint(lessThanOrEqualTo: pathBar.trailingAnchor, constant: -8),
            pathControl.centerYAnchor.constraint(equalTo: pathBar.centerYAnchor),

            pathSeparator.topAnchor.constraint(equalTo: pathBar.bottomAnchor),
            pathSeparator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            pathSeparator.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: pathSeparator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            statusSeparator.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
            statusSeparator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            statusSeparator.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            statusLabel.topAnchor.constraint(equalTo: statusSeparator.bottomAnchor, constant: 4),
            statusLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -5),
            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            activityGroup.leadingAnchor.constraint(greaterThanOrEqualTo: statusLabel.trailingAnchor, constant: 12),
            activityGroup.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            activityGroup.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            saveProgress.widthAnchor.constraint(equalToConstant: 140),
        ])
        updatePathControl()
    }

    // MARK: - Loading

    /// Reads (or rereads) the archive. After a change, `selecting` picks the rows to select and
    /// `then` runs once the list is up to date.
    func load(selecting selection: Set<String>? = nil, then: (() -> Void)? = nil) {
        perform { [self] in
            beginActivity("Reading archive…")
            defer { endActivity() }
            var message = "“\(displayName)” has encrypted file names. Enter its password to see what's inside."
            do {
                while true {
                    let result = try await SevenZip.pipeline(ArchiveCommands.list(archive, password: password))
                    if result.isPasswordError {
                        hasEncryptedNames = true
                        if password != nil { message = "That password didn't work for “\(displayName)”. Try again." }
                        guard let entered = await askForPassword(message, button: "Open") else {
                            if catalog == nil { close() }
                            return
                        }
                        password = entered
                        continue
                    }
                    guard result.succeeded else { throw DigitZipError.failed(result.errorSummary) }
                    apply(ArchiveCatalog(parsing: result.output), selecting: selection)
                    then?()
                    return
                }
            } catch is CancellationError {
            } catch {
                await showError("Couldn't read “\(displayName)”", error)
                if catalog == nil { close() }
            }
        }
    }

    private func apply(_ newCatalog: ArchiveCatalog, selecting selection: Set<String>?) {
        let isFirstLoad = catalog == nil
        catalog = newCatalog
        knownIdentity = ArchiveEditing.identity(of: archive)
        if isFirstLoad {
            buildColumns(for: newCatalog)
            window?.makeFirstResponder(tableView)
        }
        if newCatalog.folder(at: currentPath) == nil { currentPath = "" }
        reloadRows(selecting: selection)
        if isFirstLoad, !rows.isEmpty { tableView.selectRowIndexes([0], byExtendingSelection: false) }
    }

    // MARK: - Columns

    /// 7zz fields that get their own column handling (or none).
    private static let builtInKeys: Set<String> = ["Path", "Folder", "Size", "Packed Size", "Modified"]
    private static let numericKeys: Set<String> = [
        "Volume Index", "Offset", "Version", "User ID", "Group ID", "Block", "Device Major", "Device Minor", "Links",
    ]
    private static let dateKeys: Set<String> = ["Created", "Accessed", "Modified"]
    private static let defaultVisible: Set<String> = ["name", "size", "packed", "modified", "prop:Encrypted"]

    private struct ColumnSpec {
        let id: String
        let title: String
        let width: CGFloat
        let isNumeric: Bool
    }

    private func columnSpecs(for catalog: ArchiveCatalog) -> [ColumnSpec] {
        var specs = [
            ColumnSpec(id: "size", title: "Size", width: 100, isNumeric: true),
            ColumnSpec(id: "packed", title: "Packed Size", width: 100, isNumeric: true),
            ColumnSpec(id: "modified", title: "Modified", width: 150, isNumeric: false),
        ]
        for key in catalog.entryKeys where !Self.builtInKeys.contains(key) {
            specs.append(ColumnSpec(id: "prop:\(key)", title: key, width: key == "Encrypted" ? 76 : 110,
                                    isNumeric: Self.numericKeys.contains(key)))
        }
        specs.append(ColumnSpec(id: "folders", title: "Folders", width: 70, isNumeric: true))
        specs.append(ColumnSpec(id: "files", title: "Files", width: 70, isNumeric: true))
        specs.append(ColumnSpec(id: "location", title: "Folder", width: 220, isNumeric: false))
        return specs
    }

    private var numericColumns: Set<String> = []

    private func buildColumns(for catalog: ArchiveCatalog) {
        for spec in columnSpecs(for: catalog) {
            let column = NSTableColumn(identifier: .init(spec.id))
            column.title = spec.title
            column.width = spec.width
            column.minWidth = 30
            column.isHidden = !Self.defaultVisible.contains(spec.id)
            if spec.isNumeric {
                column.headerCell.alignment = .right
                numericColumns.insert(spec.id)
            }
            tableView.addTableColumn(column)
        }
        for column in tableView.tableColumns {
            column.sortDescriptorPrototype = NSSortDescriptor(key: column.identifier.rawValue, ascending: true)
        }
        tableView.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        // Widths, order and visibility are remembered per archive type (zip, 7z, rar…), since
        // each type has different columns.
        let type = catalog.archiveProperty("Type") ?? "other"
        tableView.autosaveName = "ArchiveBrowser.\(type)"
        tableView.autosaveTableColumns = true
        updateFolderColumn()
    }

    /// The Folder column (where each file lives) only makes sense in Flat View.
    private func updateFolderColumn() {
        let id = NSUserInterfaceItemIdentifier("location")
        guard let column = tableView.tableColumn(withIdentifier: id) else { return }
        column.isHidden = !isFlatView
        // Put it right after Name so it's in view, not off to the right past the other columns.
        let index = tableView.column(withIdentifier: id)
        if isFlatView, index > 1 { tableView.moveColumn(index, toColumn: 1) }
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let column = tableView.tableColumn(withIdentifier: .init(id)) else { return }
        column.isHidden.toggle()
    }

    // MARK: - Rows

    func reloadRows(selecting paths: Set<String>? = nil) {
        let keep = paths ?? Set(selectedNodes.map(\.path))
        if let catalog {
            let source = isFlatView ? catalog.allFiles : (catalog.folder(at: currentPath) ?? catalog.root).children
            rows = sorted(source)
        } else {
            rows = []
        }
        tableView.reloadData()
        let indexes = IndexSet(rows.indices.filter { keep.contains(rows[$0].path) })
        tableView.selectRowIndexes(indexes, byExtendingSelection: false)
        if let first = indexes.first { tableView.scrollRowToVisible(first) } else { tableView.scrollRowToVisible(0) }
        updatePathControl()
        updateStatus()
        updateSubtitle()
    }

    func updateSubtitle() {
        var parts: [String] = []
        if catalog != nil, !canChange { parts.append("Read-only") }
        if isFlatView { parts.append("Flat View") }
        window?.subtitle = parts.joined(separator: " · ")
    }

    var selectedNodes: [ArchiveNode] {
        tableView.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0] : nil }
    }

    /// What an action applies to: the right-clicked row (if it's outside the selection and the
    /// action came from the right-click menu), otherwise the selection.
    func targetNodes(_ sender: Any?) -> [ArchiveNode] {
        let fromRowMenu = (sender as? NSMenuItem)?.menu === rowMenu
        let clicked = tableView.clickedRow
        if fromRowMenu, clicked >= 0, clicked < rows.count, !tableView.selectedRowIndexes.contains(clicked) {
            return [rows[clicked]]
        }
        return selectedNodes
    }

    private func sorted(_ nodes: [ArchiveNode]) -> [ArchiveNode] {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key else {
            return nodes.sorted { $0.order < $1.order } // Unsorted: the archive's own order
        }
        return nodes.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder } // folders first, like 7-Zip
            var result = compare(a, b, key: key)
            if result == .orderedSame { result = a.name.localizedStandardCompare(b.name) }
            if result == .orderedSame { return a.order < b.order }
            return descriptor.ascending ? result == .orderedAscending : result == .orderedDescending
        }
    }

    private func compare(_ a: ArchiveNode, _ b: ArchiveNode, key: String) -> ComparisonResult {
        func order<T: Comparable>(_ x: T, _ y: T) -> ComparisonResult {
            x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame
        }
        switch key {
        case "name": return a.name.localizedStandardCompare(b.name)
        case "type": return a.fileExtension.localizedStandardCompare(b.fileExtension)
        case "size": return order(a.size ?? 0, b.size ?? 0)
        case "packed": return order(a.packedSize ?? 0, b.packedSize ?? 0)
        case "modified": return order(a.modified ?? .distantPast, b.modified ?? .distantPast)
        case "folders": return order(a.folderCount, b.folderCount)
        case "files": return order(a.fileCount, b.fileCount)
        case "location": return a.parentPath.localizedStandardCompare(b.parentPath)
        default:
            let property = String(key.dropFirst("prop:".count))
            let x = a.properties[property] ?? "", y = b.properties[property] ?? ""
            if let dx = Double(x), let dy = Double(y) { return order(dx, dy) }
            if Self.dateKeys.contains(property) {
                return order(ArchiveCatalog.parseDate(x) ?? .distantPast, ArchiveCatalog.parseDate(y) ?? .distantPast)
            }
            return x.localizedStandardCompare(y)
        }
    }

    // MARK: Cell text

    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    static func number<T: BinaryInteger>(_ value: T) -> String {
        numberFormatter.string(from: NSNumber(value: Int64(value))) ?? "\(value)"
    }

    /// "136,210 bytes (133 KB)"
    static func bytes(_ value: UInt64) -> String {
        let short = ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
        return "\(number(value)) bytes" + (value >= 1000 ? " (\(short))" : "")
    }

    private func text(for node: ArchiveNode, column: String) -> String {
        switch column {
        case "name": return node.name
        case "size": return node.size.map(Self.number) ?? ""
        case "packed": return node.packedSize.map(Self.number) ?? ""
        case "modified": return node.modified.map(Self.dateFormatter.string) ?? ""
        case "folders": return node.isFolder ? Self.number(node.folderCount) : ""
        case "files": return node.isFolder ? Self.number(node.fileCount) : ""
        case "location": return node.parentPath
        default:
            let property = String(column.dropFirst("prop:".count))
            let value = node.properties[property] ?? ""
            if Self.dateKeys.contains(property), let date = ArchiveCatalog.parseDate(value) {
                return Self.dateFormatter.string(from: date)
            }
            return value
        }
    }

    private var iconCache: [String: NSImage] = [:]

    private func icon(for node: ArchiveNode) -> NSImage {
        let key = node.isFolder ? "/folder" : node.fileExtension
        if let cached = iconCache[key] { return cached }
        let type = node.isFolder ? UTType.folder : (UTType(filenameExtension: node.fileExtension) ?? .data)
        let image = NSWorkspace.shared.icon(for: type)
        image.size = NSSize(width: 16, height: 16)
        iconCache[key] = image
        return image
    }

    // MARK: - Status bar and path bar

    private func updateStatus() {
        guard catalog != nil else { statusLabel.stringValue = ""; return }
        let selected = selectedNodes
        let count = MenuStyle.current == .sevenZip
            ? "\(selected.count) / \(rows.count) object(s) selected"
            : "\(selected.count) of \(rows.count) selected"
        let size = selected.reduce(UInt64(0)) { $0 + ($1.size ?? 0) }
        statusLabel.stringValue = selected.isEmpty ? count : "\(count)  ·  \(Self.bytes(size))"
    }

    private func updatePathControl() {
        var items: [NSPathControlItem] = []
        let root = NSPathControlItem()
        root.title = displayName
        let archiveIcon = NSWorkspace.shared.icon(forFile: archive.path)
        archiveIcon.size = NSSize(width: 16, height: 16)
        root.image = archiveIcon
        items.append(root)
        if !isFlatView {
            let folderIcon = NSWorkspace.shared.icon(for: .folder)
            folderIcon.size = NSSize(width: 16, height: 16)
            for component in currentPath.split(separator: "/") {
                let item = NSPathControlItem()
                item.title = String(component)
                item.image = folderIcon
                items.append(item)
            }
        }
        pathControl.pathItems = items
    }

    @objc private func pathClicked(_ sender: NSPathControl) {
        guard let clicked = sender.clickedPathItem,
              let index = sender.pathItems.firstIndex(of: clicked) else { return }
        let components = currentPath.split(separator: "/").prefix(index)
        leaveFlatView()
        navigate(to: components.joined(separator: "/"))
    }

    // MARK: - Activity (spinner in the status bar)

    func beginActivity(_ text: String) {
        activities.append(text)
        activityLabel.stringValue = text
        spinner.startAnimation(nil)
    }

    func endActivity() {
        if !activities.isEmpty { activities.removeFirst() }
        activityLabel.stringValue = activities.last ?? ""
        if activities.isEmpty { spinner.stopAnimation(nil) }
    }

    /// Runs async work tied to this window: it's canceled (stopping 7zz) when the window closes.
    func perform(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        tasks[id] = Task { [weak self] in
            await work()
            self?.tasks[id] = nil
        }
    }

    // MARK: - Navigation

    func navigate(to path: String, selecting selection: String? = nil, recordHistory: Bool = true) {
        if recordHistory, path != currentPath {
            backStack.append(currentPath)
            forwardStack.removeAll()
        }
        currentPath = path
        reloadRows(selecting: selection.map { [$0] } ?? [])
        if selection == nil, !rows.isEmpty { tableView.selectRowIndexes([0], byExtendingSelection: false) }
    }

    func leaveFlatView() {
        guard isFlatView else { return }
        isFlatView = false
        updateFolderColumn()
    }

    @objc private func doubleClicked(_ sender: Any?) {
        guard tableView.clickedRow >= 0 else { return }
        openItems(sender)
    }

    // MARK: - Extracting to the temp folder

    /// Extracts `nodes` (keeping their paths) into a new folder inside this window's temp
    /// folder, asking for the password if needed. Returns nil if the user cancels.
    private func extractToTemporaryFolder(_ nodes: [ArchiveNode], activity: String,
                                          into folder: URL? = nil) async throws -> URL? {
        let folder = folder ?? temporaryRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        beginActivity(activity)
        defer { endActivity() }
        var message = "“\(displayName)” is password-protected."
        while true {
            let result = try await SevenZip.pipeline(
                ArchiveCommands.extract(archive, paths: nodes.map(\.path), into: folder, password: password))
            if result.succeeded { return folder }
            try? FileManager.default.removeItem(at: folder)
            guard result.isPasswordError else { throw DigitZipError.failed(result.errorSummary) }
            if password != nil { message = "That password didn't work for “\(displayName)”. Try again." }
            guard let entered = await askForPassword(message, button: "OK") else { return nil }
            password = entered
        }
    }

    // MARK: - Prompts

    func askForPassword(_ message: String, button: String) async -> String? {
        guard let window else { return nil }
        let alert = NSAlert()
        alert.messageText = "Password Required"
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let response = await alert.beginSheetModal(for: window)
        return response == .alertFirstButtonReturn ? field.stringValue : nil
    }

    func showError(_ title: String, _ error: Error) async {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        if window.attachedSheet == nil {
            _ = await alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - Closing

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard isSaving else { return true }
        let alert = NSAlert()
        alert.messageText = "DigitZip is still saving changes to “\(displayName)”"
        alert.informativeText = "If you stop now, the archive is left as it was before this change."
        alert.addButton(withTitle: "Keep Saving")
        alert.addButton(withTitle: "Stop and Close")
        alert.beginSheetModal(for: sender) { response in
            if response == .alertSecondButtonReturn { sender.close() } // closing stops 7zz
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        if isControllingQuickLook, QLPreviewPanel.sharedPreviewPanelExists() {
            QLPreviewPanel.shared().orderOut(nil)
        }
        editUndoManager.removeAllActions()
        versions.discardAll()
        try? FileManager.default.removeItem(at: temporaryRoot)
        if let ownedTemporaryFolder { try? FileManager.default.removeItem(at: ownedTemporaryFolder) }
        onClose?()
    }
}

// MARK: - Actions

extension ArchiveBrowserController: ArchiveBrowserActions {
    @objc func openItems(_ sender: Any?) {
        let nodes = targetNodes(sender)
        guard let first = nodes.first else { return }
        if first.isFolder {
            leaveFlatView()
            navigate(to: first.path)
        } else if first.isArchive, nodes.count == 1 {
            openInside(sender) // like 7-Zip: Enter on an archive browses into it
        } else {
            let files = nodes.filter { !$0.isFolder }
            perform { [self] in
                do {
                    let activity = files.count == 1 ? "Opening “\(files[0].name)”…" : "Opening \(files.count) files…"
                    guard let folder = try await extractToTemporaryFolder(files, activity: activity) else { return }
                    for file in files { NSWorkspace.shared.open(folder.appendingPathComponent(file.path)) }
                } catch is CancellationError {
                } catch {
                    await showError("Couldn't open the file", error)
                }
            }
        }
    }

    @objc func openInside(_ sender: Any?) {
        let nodes = targetNodes(sender)
        guard nodes.count == 1, let node = nodes.first, node.isArchive else { return }
        // The nested archive gets its own temp folder, which its window deletes when it closes.
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DigitZip-\(UUID().uuidString)", isDirectory: true)
        perform { [self] in
            do {
                guard try await extractToTemporaryFolder([node], activity: "Opening “\(node.name)”…", into: folder) != nil
                else { return }
                onOpenNested?(folder.appendingPathComponent(node.path), "\(displayName) ▸ \(node.name)", folder)
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: folder)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                await showError("Couldn't open “\(node.name)”", error)
            }
        }
    }

    @objc func toggleQuickLook(_ sender: Any?) {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().orderOut(nil)
        } else {
            preparePreview(show: true)
        }
    }

    @objc func copyTo(_ sender: Any?) {
        chooseDestination(for: targetNodes(sender))
    }

    @objc func extractAll(_ sender: Any?) {
        chooseDestination(for: [])
    }

    @objc func testArchive(_ sender: Any?) {
        queue.enqueue([.test(ArchiveTest(archive: archive, displayName: displayName, password: password,
                                         onPasswordAccepted: { [weak self] in self?.password = $0 }))])
    }

    @objc func showProperties(_ sender: Any?) {
        guard let window, let catalog else { return }
        let wholeArchive = (sender as? NSMenuItem)?.representedObject as? String == "archive"
        let nodes = wholeArchive ? [] : targetNodes(sender)
        let style = MenuStyle.current
        var sheet: NSWindow?
        let view = ArchivePropertiesView(
            title: nodes.count == 1 ? "\(style.properties): \(nodes[0].name)" : style.properties,
            sections: propertySections(for: nodes, in: catalog),
            onDone: { [weak window] in if let sheet { window?.endSheet(sheet) } }
        )
        let controller = NSHostingController(rootView: view)
        sheet = NSWindow(contentViewController: controller)
        sheet?.setContentSize(NSSize(width: 520, height: 440))
        if let sheet { window.beginSheet(sheet) }
    }

    @objc func invertSelection(_ sender: Any?) {
        let all = IndexSet(integersIn: 0..<rows.count)
        tableView.selectRowIndexes(all.subtracting(tableView.selectedRowIndexes), byExtendingSelection: false)
    }

    @objc func sortBy(_ sender: Any?) {
        guard let tag = (sender as? NSMenuItem)?.tag, let sort = BrowserSort(rawValue: tag) else { return }
        tableView.sortDescriptors = sort.key.map { [NSSortDescriptor(key: $0, ascending: true)] } ?? []
        if sort == .unsorted { reloadRows() } // no change notification when clearing an already-empty list
    }

    @objc func toggleFlatView(_ sender: Any?) {
        isFlatView.toggle()
        updateFolderColumn()
        reloadRows()
    }

    @objc func goBack(_ sender: Any?) {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(currentPath)
        leaveFlatView()
        navigate(to: previous, selecting: nil, recordHistory: false)
    }

    @objc func goForward(_ sender: Any?) {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(currentPath)
        leaveFlatView()
        navigate(to: next, selecting: nil, recordHistory: false)
    }

    @objc func goUp(_ sender: Any?) {
        guard !currentPath.isEmpty, !isFlatView else { return }
        let parent = (currentPath as NSString).deletingLastPathComponent
        navigate(to: parent, selecting: currentPath) // select the folder we came out of
    }

    @objc func goToRoot(_ sender: Any?) {
        leaveFlatView()
        navigate(to: "")
    }

    @objc func refresh(_ sender: Any?) {
        load()
    }

    // MARK: Helpers for actions

    private func chooseDestination(for nodes: [ArchiveNode]) {
        guard let window, catalog != nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Extract"
        panel.message = nodes.isEmpty
            ? "Choose where to extract everything from “\(displayName)”."
            : "Choose where to extract \(nodes.count == 1 ? "“\(nodes[0].name)”" : "\(nodes.count) items")."
        panel.directoryURL = ownedTemporaryFolder == nil
            ? archive.deletingLastPathComponent()
            : FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        // Extracting everything: offer a folder named after the archive, like 7-Zip's "name\".
        let folderName = ArchiveTypes.baseName(archive)
        let checkbox = NSButton(checkboxWithTitle: "Put in a new folder “\(folderName)”", target: nil, action: nil)
        checkbox.state = .on
        if nodes.isEmpty {
            let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 36))
            checkbox.frame = NSRect(x: 16, y: 8, width: 330, height: 20)
            accessory.addSubview(checkbox)
            panel.accessoryView = accessory
            panel.isAccessoryViewDisclosed = true
        }

        let paths = nodes.map(\.path)
        let basePath = isFlatView ? "" : currentPath
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, var destination = panel.url else { return }
            if nodes.isEmpty, checkbox.state == .on {
                destination = destination.appendingPathComponent(folderName, isDirectory: true)
            }
            queue.enqueue([.extractItems(ArchiveExtraction(
                archive: archive, displayName: displayName, paths: paths, basePath: basePath,
                destination: destination, password: password,
                onPasswordAccepted: { [weak self] in self?.password = $0 }
            ))])
        }
    }

    private func propertySections(for nodes: [ArchiveNode], in catalog: ArchiveCatalog) -> [[ArchivePropertiesView.Row]] {
        typealias Row = ArchivePropertiesView.Row
        var selection: [Row] = []
        if nodes.count == 1, let node = nodes.first {
            selection.append(Row(name: "Name", value: node.name))
            selection.append(Row(name: "Path", value: node.path))
            if let size = node.size { selection.append(Row(name: "Size", value: Self.bytes(size))) }
            if let packed = node.packedSize { selection.append(Row(name: "Packed Size", value: Self.bytes(packed))) }
            if node.isFolder {
                selection.append(Row(name: "Folders", value: Self.number(node.folderCount)))
                selection.append(Row(name: "Files", value: Self.number(node.fileCount)))
            }
            if let modified = node.modified { selection.append(Row(name: "Modified", value: Self.dateFormatter.string(from: modified))) }
            for key in catalog.entryKeys where !Self.builtInKeys.contains(key) {
                let value = text(for: node, column: "prop:\(key)")
                if !value.isEmpty { selection.append(Row(name: key, value: value)) }
            }
        } else {
            // Several items, or nothing selected (the whole archive).
            let items = nodes.isEmpty ? catalog.root.children : nodes
            let size = items.reduce(UInt64(0)) { $0 + ($1.size ?? 0) }
            let packed = items.reduce(UInt64(0)) { $0 + ($1.packedSize ?? 0) }
            let folders = items.reduce(0) { $0 + ($1.isFolder ? 1 + $1.folderCount : 0) }
            let files = items.reduce(0) { $0 + ($1.isFolder ? $1.fileCount : 1) }
            if !nodes.isEmpty { selection.append(Row(name: "Selected", value: "\(nodes.count) items")) }
            selection.append(Row(name: "Size", value: Self.bytes(size)))
            selection.append(Row(name: "Packed Size", value: Self.bytes(packed)))
            selection.append(Row(name: "Folders", value: Self.number(folders)))
            selection.append(Row(name: "Files", value: Self.number(files)))
        }

        var archiveRows = [Row(name: "Archive", value: ownedTemporaryFolder == nil ? archive.path : displayName)]
        if ArchiveTypes.isTarball(archive) {
            archiveRows.append(Row(name: "Compression", value: archive.pathExtension))
        }
        for (key, value) in catalog.archiveProperties where key != "Path" && !value.isEmpty {
            let shown = ["Physical Size", "Headers Size", "Tail Size"].contains(key)
                ? UInt64(value).map(Self.bytes) ?? value
                : value
            archiveRows.append(Row(name: key, value: shown))
        }
        if password != nil { archiveRows.append(Row(name: "Password", value: "Entered")) }
        return [selection, archiveRows]
    }

    // MARK: Quick Look

    /// Extracts the selected files and shows (or updates) the Quick Look panel.
    fileprivate func preparePreview(show: Bool) {
        let files = selectedNodes.filter { !$0.isFolder }
        previewGeneration += 1
        let generation = previewGeneration
        guard !files.isEmpty else {
            quickLookURLs = []
            if isControllingQuickLook { QLPreviewPanel.shared().reloadData() }
            return
        }
        perform { [self] in
            do {
                let activity = files.count == 1 ? "Preparing “\(files[0].name)”…" : "Preparing \(files.count) files…"
                guard let folder = try await extractToTemporaryFolder(files, activity: activity),
                      generation == previewGeneration else { return }
                quickLookURLs = files.map { folder.appendingPathComponent($0.path) }
                if show {
                    QLPreviewPanel.shared().makeKeyAndOrderFront(nil)
                } else if isControllingQuickLook {
                    QLPreviewPanel.shared().reloadData()
                }
            } catch is CancellationError {
            } catch {
                await showError("Couldn't preview the file", error)
            }
        }
    }
}

// MARK: - Menus and validation

extension ArchiveBrowserController: NSMenuItemValidation, NSToolbarItemValidation, NSMenuDelegate {
    private func canPerform(_ action: Selector?, sender: Any?) -> Bool {
        guard let action, catalog != nil else { return false }
        switch action {
        case #selector(openItems(_:)):
            return !targetNodes(sender).isEmpty
        case #selector(openInside(_:)):
            let nodes = targetNodes(sender)
            return nodes.count == 1 && nodes[0].isArchive
        case #selector(toggleQuickLook(_:)):
            return selectedNodes.contains { !$0.isFolder }
                || (QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible)
        case #selector(invertSelection(_:)):
            return !rows.isEmpty
        case #selector(goBack(_:)):
            return !backStack.isEmpty
        case #selector(goForward(_:)):
            return !forwardStack.isEmpty
        case #selector(goUp(_:)):
            return !currentPath.isEmpty && !isFlatView
        case #selector(goToRoot(_:)):
            return !currentPath.isEmpty || isFlatView
        case #selector(refresh(_:)):
            return !isSaving
        case #selector(addFiles(_:)), #selector(newFolder(_:)):
            return canEditNow
        case #selector(deleteItems(_:)):
            return canEditNow && !targetNodes(sender).isEmpty
        case #selector(renameItem(_:)):
            return canEditNow && targetNodes(sender).count == 1
        case #selector(toggleReadOnly(_:)):
            return readOnlyReason == nil && !isSaving
        default:
            return true
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(sortBy(_:)):
            let key = tableView.sortDescriptors.first?.key
            menuItem.state = BrowserSort(rawValue: menuItem.tag)?.key == key ? .on : .off
        case #selector(toggleFlatView(_:)):
            menuItem.state = isFlatView ? .on : .off
        case #selector(toggleReadOnly(_:)):
            menuItem.state = canChange ? .off : .on
        default:
            break
        }
        return canPerform(menuItem.action, sender: menuItem)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        if item.action == #selector(toggleFlatView(_:)) {
            item.image = NSImage(systemSymbolName: isFlatView ? "list.bullet.indent" : "list.bullet",
                                 accessibilityDescription: "Flat View")
        }
        if item.action == #selector(toggleReadOnly(_:)) {
            let locked = catalog == nil || !canChange
            item.image = NSImage(systemSymbolName: locked ? "lock.fill" : "lock.open", accessibilityDescription: "Read-only")
            item.toolTip = readOnlyReason
                ?? (locked ? "Read-only: click to allow changes" : "Changes allowed: click to make read-only")
        }
        return canPerform(item.action, sender: item)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === headerMenu {
            for column in tableView.tableColumns where !["name", "location"].contains(column.identifier.rawValue) {
                let item = NSMenuItem(title: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = column.identifier.rawValue
                item.state = column.isHidden ? .off : .on
                menu.addItem(item)
            }
            return
        }
        guard menu === rowMenu, catalog != nil else { return }

        let style = MenuStyle.current
        /// Adds an item; disabled items are grayed out (7-Zip style) or left out (macOS style).
        func add(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [],
                 archiveWide: Bool = false) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            if archiveWide { item.representedObject = "archive" }
            let enabled = canPerform(action, sender: item)
            if !enabled, !style.showsUnavailableInContextMenu { return }
            if style.showsShortcutsInContextMenu {
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = modifiers
            }
            menu.addItem(item)
        }
        func separator() {
            if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
        }

        let clicked = tableView.clickedRow
        if clicked < 0 || clicked >= rows.count {
            // Empty space in the list: archive-wide actions.
            add("Add…", #selector(addFiles(_:)))
            add("Extract All…", #selector(extractAll(_:)))
            add("Test Archive", #selector(testArchive(_:)))
            separator()
            add("New Folder", #selector(newFolder(_:)), "n", [.command, .shift])
            separator()
            add("Refresh", #selector(refresh(_:)), "r", .command)
            add(style.properties, #selector(showProperties(_:)), "i", .command, archiveWide: true)
            return
        }

        add("Open", #selector(openItems(_:)), MenuKey.returnKey)
        add("Open Inside", #selector(openInside(_:)), MenuKey.down, [.command, .option])
        add(style.view, #selector(toggleQuickLook(_:)), MenuKey.space)
        separator()
        add(style.copyTo, #selector(copyTo(_:)), "e", [.command, .shift])
        separator()
        add("Rename", #selector(renameItem(_:)), MenuKey.f2)
        add("Delete", #selector(deleteItems(_:)), MenuKey.backspace, .command)
        separator()
        add(style.properties, #selector(showProperties(_:)), "i", .command)
        if menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
    }
}

// MARK: - Toolbar

private extension NSToolbarItem.Identifier {
    static let back = Self("back")
    static let forward = Self("forward")
    static let up = Self("up")
    static let extract = Self("extract")
    static let test = Self("test")
    static let info = Self("info")
    static let quickLook = Self("quickLook")
    static let flatView = Self("flatView")
    static let add = Self("add")
    static let delete = Self("delete")
    static let newFolder = Self("newFolder")
    static let readOnly = Self("readOnly")
}

extension ArchiveBrowserController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.back, .forward, .up, .space, .add, .extract, .test, .delete, .info, .flexibleSpace, .readOnly]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.back, .forward, .up, .add, .extract, .test, .delete, .info, .quickLook, .flatView, .newFolder, .readOnly,
         .space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let style = MenuStyle.current
        let spec: (label: String, symbol: String, action: Selector, tip: String)
        switch identifier {
        case .back: spec = ("Back", "chevron.left", #selector(goBack(_:)), "Go back")
        case .forward: spec = ("Forward", "chevron.right", #selector(goForward(_:)), "Go forward")
        case .up: spec = ("Up", "arrow.up", #selector(goUp(_:)), "Up one level")
        case .extract: spec = ("Extract", "arrow.down.doc", #selector(copyTo(_:)), "Extract the selected items, or everything if nothing is selected")
        case .test: spec = ("Test", "checkmark.seal", #selector(testArchive(_:)), "Test the archive for errors")
        case .info: spec = ("Info", "info.circle", #selector(showProperties(_:)), style.properties)
        case .quickLook: spec = (style.view, "eye", #selector(toggleQuickLook(_:)), "Preview the selected files")
        case .flatView: spec = ("Flat View", "list.bullet", #selector(toggleFlatView(_:)), "Show every file in the archive in one list")
        case .add: spec = ("Add", "plus", #selector(addFiles(_:)), "Add files and folders to the archive")
        case .delete: spec = ("Delete", "trash", #selector(deleteItems(_:)), "Delete the selected items from the archive")
        case .newFolder: spec = ("New Folder", "folder.badge.plus", #selector(newFolder(_:)), "Create a folder in the archive")
        case .readOnly: spec = ("Read-only", "lock.fill", #selector(toggleReadOnly(_:)), "Read-only")
        default: return nil
        }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = spec.label
        item.paletteLabel = spec.label
        item.toolTip = spec.tip
        item.image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.label)
        item.action = spec.action
        item.target = self
        item.isBordered = true
        item.isNavigational = [.back, .forward, .up].contains(identifier)
        return item
    }
}

// MARK: - Table

extension ArchiveBrowserController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, row < rows.count else { return nil }
        let id = tableColumn.identifier
        let isName = id.rawValue == "name"
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView
            ?? makeCell(id, withIcon: isName, numeric: numericColumns.contains(id.rawValue))
        let node = rows[row]
        cell.textField?.stringValue = text(for: node, column: id.rawValue)
        if isName {
            cell.imageView?.image = icon(for: node)
            cell.textField?.isEditable = canEditNow // Rename: F2, or click a selected name
        }
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, withIcon: Bool, numeric: Bool) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let label = NSTextField(labelWithString: "")
        label.lineBreakMode = withIcon ? .byTruncatingMiddle : .byTruncatingTail
        label.alignment = numeric ? .right : .left
        if numeric { label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) }
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(label)
        cell.textField = label
        var constraints = [
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ]
        if withIcon {
            label.target = self
            label.action = #selector(nameEdited(_:))
            label.cell?.sendsActionOnEndEditing = true
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(image)
            cell.imageView = image
            constraints += [
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 5),
            ]
        } else {
            constraints.append(label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2))
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        reloadRows()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateStatus()
        if isControllingQuickLook, QLPreviewPanel.shared().isVisible { preparePreview(show: false) }
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        tableColumn?.identifier.rawValue == "name" && row < rows.count ? rows[row].name : nil
    }

    /// Keep Name as the first column.
    func tableView(_ tableView: NSTableView, shouldReorderColumn columnIndex: Int, toColumn newColumnIndex: Int) -> Bool {
        columnIndex != 0 && newColumnIndex != 0
    }

    // Dragging out to Finder: a file promise per row, kept by extracting when Finder asks.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row < rows.count else { return nil }
        let node = rows[row]
        let type = node.isFolder ? UTType.folder : (UTType(filenameExtension: node.fileExtension) ?? .data)
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
        provider.userInfo = node.path
        return provider
    }
}

// MARK: - Drag out (file promises)

extension ArchiveBrowserController: NSFilePromiseProviderDelegate {
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        ((filePromiseProvider.userInfo as? String).map { ($0 as NSString).lastPathComponent }) ?? "Untitled"
    }

    /// Called when Finder wants the file: extract it, then move it to where it was dropped.
    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                                         completionHandler: @escaping (Error?) -> Void) {
        let path = filePromiseProvider.userInfo as? String
        Task { @MainActor in
            self.writePromise(path: path, to: url, completionHandler: completionHandler)
        }
    }

    private func writePromise(path: String?, to url: URL, completionHandler: @escaping (Error?) -> Void) {
        guard let path, let node = catalog?.node(at: path) else {
            completionHandler(CocoaError(.fileNoSuchFile))
            return
        }
        perform { [self] in
            do {
                guard let folder = try await extractToTemporaryFolder([node], activity: "Extracting “\(node.name)”…") else {
                    completionHandler(CocoaError(.userCancelled))
                    return
                }
                let extracted = folder.appendingPathComponent(node.path)
                if node.isFolder { MacJunk.remove(inside: extracted) }
                try FileManager.default.moveItem(at: extracted, to: url)
                completionHandler(nil)
            } catch {
                completionHandler(error)
                if !(error is CancellationError) { await showError("Couldn't extract “\(node.name)”", error) }
            }
        }
    }
}

// MARK: - Quick Look panel

extension ArchiveBrowserController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        quickLookURLs.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        quickLookURLs[index] as NSURL
    }

    /// Arrow keys etc. pressed while the panel is in front move the selection in the list.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        tableView.keyDown(with: event)
        return true
    }

    fileprivate func beginQuickLook(_ panel: QLPreviewPanel) {
        isControllingQuickLook = true
        panel.dataSource = self
        panel.delegate = self
    }

    fileprivate func endQuickLook(_ panel: QLPreviewPanel) {
        isControllingQuickLook = false
        panel.dataSource = nil
        panel.delegate = nil
    }
}

/// The list, with Windows-style keys: Enter opens, Backspace goes up, "\" goes to the top,
/// Space toggles Quick Look. It also hosts Quick Look, which looks for a controller in the
/// responder chain starting here.
final class BrowserTableView: NSTableView {
    weak var browser: ArchiveBrowserController?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        guard modifiers.isEmpty, let browser else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 36, 76: browser.openItems(nil) // Return, keypad Enter
        case 51: browser.goUp(nil) // Delete (Backspace)
        case 117: browser.deleteItems(nil) // Forward Delete, Windows' Delete key
        case 49: browser.toggleQuickLook(nil) // Space
        default:
            if event.charactersIgnoringModifiers == "\\" {
                browser.goToRoot(nil)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        browser?.beginQuickLook(panel)
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        browser?.endQuickLook(panel)
    }
}
