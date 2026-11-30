import AppKit

/// Changing an archive from its browser window: Add (toolbar, File menu, drag in from Finder),
/// Delete, Rename, New Folder, the Read-only lock, and Undo / Redo. Each change runs one 7zz
/// command (see ArchiveEditing.swift) and then rereads the archive.
extension ArchiveBrowserController {
    /// Why this archive can't be changed at all (its format, permissions…), or nil if it can.
    var readOnlyReason: String? {
        guard let catalog else { return nil }
        return ArchiveEditing.readOnlyReason(archive: archive, catalog: catalog, isNested: ownedTemporaryFolder != nil)
    }

    /// The archive can be changed and the Read-only lock is off.
    var canChange: Bool { readOnlyReason == nil && !isLocked }

    /// …and nothing is being saved or renamed right now.
    var canEditNow: Bool { catalog != nil && canChange && !isSaving && tableView.currentEditor() == nil }

    private var editOptions: ArchiveEditing.Options {
        ArchiveEditing.Options(password: password,
                               keepNamesEncrypted: hasEncryptedNames && catalog?.archiveProperty("Type") == "7z")
    }

    /// Where new items go: the folder being viewed (the top level in Flat View).
    private var destinationFolder: String { isFlatView ? "" : currentPath }

    // MARK: - Read-only lock

    @objc func toggleReadOnly(_ sender: Any?) {
        guard readOnlyReason == nil, !isSaving else { return }
        tableView.abortEditing()
        isLocked.toggle()
        UserDefaults.standard.set(isLocked, forKey: "browserReadOnly")
        tableView.reloadData() // names become editable or not
        updateSubtitle()
        window?.toolbar?.validateVisibleItems()
    }

    // MARK: - Add

    @objc func addFiles(_ sender: Any?) {
        guard canEditNow, let window else { return }
        let folder = destinationFolder
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose files and folders to add to \(describe(folder))."
        panel.directoryURL = archive.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            self?.add(panel.urls, to: folder)
        }
    }

    /// "“Photos” in “Trip.zip”", or "“Trip.zip”" for the top level.
    private func describe(_ folder: String) -> String {
        folder.isEmpty ? "“\(displayName)”" : "“\((folder as NSString).lastPathComponent)” in “\(displayName)”"
    }

    private enum NameClashChoice { case keepBoth, replace, skip }

    /// Adds files and folders from disk to `folder` inside the archive, asking what to do about
    /// names that are already there.
    func add(_ urls: [URL], to folder: String) {
        guard canEditNow, let catalog, let window, !urls.isEmpty else { return }
        let archivePath = archive.standardizedFileURL.path
        if urls.contains(where: { archivePath == $0.standardizedFileURL.path || archivePath.hasPrefix($0.standardizedFileURL.path + "/") }) {
            perform { [self] in
                await showError("Can't add “\(displayName)” to itself",
                                DigitZipError.failed("Choose files and folders that don't include the archive."))
            }
            return
        }

        let existing = catalog.folder(at: folder)?.children ?? []
        let existingNames = Set(existing.map(\.name))
        let clashes = urls.map(\.lastPathComponent).filter(existingNames.contains)
        guard !clashes.isEmpty else {
            finishAdding(urls, to: folder, existing: existingNames, choice: .replace)
            return
        }

        let alert = NSAlert()
        alert.messageText = clashes.count == 1
            ? "“\(clashes[0])” is already in \(describe(folder))"
            : "\(clashes.count) items are already in \(describe(folder))"
        var details: [String] = []
        if clashes.count > 1 {
            details.append(clashes.prefix(5).map { "• \($0)" }.joined(separator: "\n")
                           + (clashes.count > 5 ? "\n…and \(clashes.count - 5) more" : ""))
        }
        if existing.contains(where: { $0.isFolder && clashes.contains($0.name) }) {
            details.append("Replacing a folder adds to it: files with the same names are replaced, others are kept.")
        }
        alert.informativeText = details.joined(separator: "\n\n")
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            let choice: NameClashChoice
            switch response {
            case .alertFirstButtonReturn: choice = .keepBoth
            case .alertSecondButtonReturn: choice = .replace
            case .alertThirdButtonReturn: choice = .skip
            default: return
            }
            self?.finishAdding(urls, to: folder, existing: existingNames, choice: choice)
        }
    }

    private func finishAdding(_ urls: [URL], to folder: String, existing: Set<String>, choice: NameClashChoice) {
        var taken = existing
        var used: Set<String> = []
        var items: [(source: URL?, name: String)] = []
        for url in urls {
            var name = url.lastPathComponent
            if existing.contains(name) {
                switch choice {
                case .skip: continue
                case .replace: break
                case .keepBoth: name = ArchiveEditing.uniqueName(name, taken: taken)
                }
            }
            // Two items with the same name (from different folders): keep both.
            if used.contains(name) { name = ArchiveEditing.uniqueName(name, taken: taken.union(used)) }
            used.insert(name)
            taken.insert(name)
            items.append((url, name))
        }
        guard !items.isEmpty else { return }

        let stage: AddStage
        do {
            stage = try AddStage(in: temporaryRoot, destination: folder, items: items)
        } catch {
            perform { [self] in await showError("Couldn't add to “\(displayName)”", error) }
            return
        }
        let paths = Set(items.map { folder.isEmpty ? $0.name : "\(folder)/\($0.name)" })
        let activity = items.count == 1 ? "Adding “\(items[0].name)”…" : "Adding \(items.count) items…"
        let replaces = choice == .replace && items.contains { existing.contains($0.name) }
        runChange("Add", activity: activity, encryptsNewFiles: true, recompresses: replaces, workingDirectory: stage.root,
                  selecting: paths, cleanup: stage.remove) { [archive] in
            ArchiveEditing.add(archive, options: $0)
        }
    }

    // MARK: Drag in from Finder

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        // Not our own rows being dragged out, and only when the archive can be changed.
        guard (info.draggingSource as AnyObject?) !== tableView, canEditNow, !droppedFiles(info).isEmpty else { return [] }
        tableView.setDropRow(-1, dropOperation: .on) // the whole list: into the folder being viewed
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let urls = droppedFiles(info)
        guard canEditNow, !urls.isEmpty else { return false }
        let folder = destinationFolder
        // After the drag has finished, so the sheet isn't shown in the middle of it.
        DispatchQueue.main.async { [weak self] in self?.confirmDrop(urls, into: folder) }
        return true
    }

    private func droppedFiles(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// Like 7-Zip, ask before adding what was dropped (it's easy to drop on the wrong window).
    private func confirmDrop(_ urls: [URL], into folder: String) {
        guard let window else { return }
        if UserDefaults.standard.bool(forKey: ArchiveEditing.skipDropConfirmationKey) {
            add(urls, to: folder)
            return
        }
        let alert = NSAlert()
        alert.messageText = urls.count == 1
            ? "Add “\(urls[0].lastPathComponent)” to \(describe(folder))?"
            : "Add \(urls.count) items to \(describe(folder))?"
        alert.informativeText = "You can undo this with Edit ▸ Undo until you close this window."
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on {
                UserDefaults.standard.set(true, forKey: ArchiveEditing.skipDropConfirmationKey)
            }
            self?.add(urls, to: folder)
        }
    }

    // MARK: - Delete

    @objc func deleteItems(_ sender: Any?) {
        let nodes = targetNodes(sender)
        guard canEditNow, !nodes.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if nodes.count == 1 {
            alert.messageText = "Delete “\(nodes[0].name)” from the archive?"
            alert.informativeText = nodes[0].isFolder ? "Everything in the folder is deleted too. " : ""
        } else {
            alert.messageText = "Delete \(nodes.count) items from the archive?"
        }
        alert.informativeText += "You can undo this with Edit ▸ Undo until you close this window."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let paths = nodes.map(\.path)
        let activity = nodes.count == 1 ? "Deleting “\(nodes[0].name)”…" : "Deleting \(nodes.count) items…"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            runChange("Delete", activity: activity, recompresses: true, selecting: []) { [archive] in
                ArchiveEditing.delete(archive, paths: paths, options: $0)
            }
        }
    }

    // MARK: - Rename

    @objc func renameItem(_ sender: Any?) {
        let nodes = targetNodes(sender)
        guard canEditNow, nodes.count == 1, let row = rows.firstIndex(where: { $0 === nodes[0] }) else { return }
        beginRenaming(row: row)
    }

    /// Starts editing a name in the list, with the name selected but not its extension (like Finder).
    func beginRenaming(row: Int) {
        let column = tableView.column(withIdentifier: .init("name"))
        guard column >= 0, row < rows.count else { return }
        tableView.selectRowIndexes([row], byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
        tableView.editColumn(column, row: row, with: nil, select: true)
        let node = rows[row]
        let ext = (node.name as NSString).pathExtension
        if !node.isFolder, !ext.isEmpty, let editor = tableView.currentEditor() {
            editor.selectedRange = NSRange(location: 0, length: (node.name as NSString).length - (ext as NSString).length - 1)
        }
    }

    /// The name field's action, sent when editing ends.
    @objc func nameEdited(_ sender: NSTextField) {
        let row = tableView.row(for: sender)
        guard row >= 0, row < rows.count else { return }
        let node = rows[row]
        let newName = sender.stringValue
        guard newName != node.name, canChange, !isSaving else {
            sender.stringValue = node.name
            return
        }
        var problem = ArchiveEditing.problem(withName: newName)
        if problem == nil, node.parent?.children.contains(where: { $0 !== node && $0.name == newName }) == true {
            problem = "“\(newName)” is already taken. Choose a different name."
        }
        if let problem {
            sender.stringValue = node.name
            perform { [self] in await showError("Couldn't rename “\(node.name)”", DigitZipError.failed(problem)) }
            return
        }
        let oldPath = node.path
        let newPath = node.parentPath.isEmpty ? newName : "\(node.parentPath)/\(newName)"
        runChange("Rename", activity: "Renaming “\(node.name)”…", selecting: [newPath]) { [archive] in
            ArchiveEditing.rename(archive, from: oldPath, to: newPath, options: $0)
        }
    }

    // MARK: - New Folder

    @objc func newFolder(_ sender: Any?) {
        guard canEditNow, let catalog else { return }
        leaveFlatView() // a new, empty folder wouldn't show in Flat View
        let folder = currentPath
        let name = ArchiveEditing.uniqueName("New Folder", taken: Set(catalog.folder(at: folder)?.children.map(\.name) ?? []))
        let path = folder.isEmpty ? name : "\(folder)/\(name)"
        let stage: AddStage
        do {
            stage = try AddStage(in: temporaryRoot, destination: folder, items: [(nil, name)])
        } catch {
            perform { [self] in await showError("Couldn't create a folder in “\(displayName)”", error) }
            return
        }
        runChange("New Folder", activity: "Creating “\(name)”…", workingDirectory: stage.root, selecting: [path],
                  cleanup: stage.remove, then: { [weak self] in
                      guard let self, let row = rows.firstIndex(where: { $0.path == path }) else { return }
                      beginRenaming(row: row)
                  }) { [archive] in
            ArchiveEditing.add(archive, options: $0)
        }
    }

    // MARK: - Running a change

    /// Runs one change to the archive: keeps the current version for Undo, runs 7zz, carries
    /// the Finder tags and permissions over to the new file, then rereads the archive.
    /// - `encryptsNewFiles`: the change adds files, which a password-protected archive encrypts.
    /// - `recompresses`: the change removes or replaces files, which in a solid 7z means
    ///   recompressing their blocks (slow for large blocks).
    /// - `selecting` / `then`: rows to select and what to do once the list is reread.
    /// - `cleanup`: runs when the change is over (removes the staging folder).
    private func runChange(_ actionName: String, activity: String, encryptsNewFiles: Bool = false, recompresses: Bool = false,
                           workingDirectory: URL? = nil, selecting selection: Set<String>,
                           cleanup: (() -> Void)? = nil, then: (() -> Void)? = nil,
                           arguments: @escaping (ArchiveEditing.Options) -> [String]) {
        guard canChange, !isSaving else { cleanup?(); return }
        isSaving = true
        window?.toolbar?.validateVisibleItems()
        perform { [self] in
            beginActivity(activity)
            var previous: URL?
            var changed = false
            do {
                if encryptsNewFiles, try await !unlockForNewFiles() { throw CancellationError() }
                if let knownIdentity, ArchiveEditing.identity(of: archive) != knownIdentity {
                    throw DigitZipError.failed("“\(displayName)” was changed by another app. It's been reloaded: try again.")
                }
                try checkFreeSpace()
                if recompresses, await !confirmLargeArchiveChange() { throw CancellationError() }
                let kept = try versions.keepCurrent()
                previous = kept
                let result = try await SevenZip.run(arguments(editOptions), workingDirectory: workingDirectory) { progress in
                    let percent = Int(progress.fraction * 100)
                    Task { @MainActor [weak self] in
                        guard let self, isSaving else { return }
                        activityLabel.stringValue = "\(activity) \(percent)%"
                        saveProgress.doubleValue = Double(percent)
                        saveProgress.isHidden = false
                    }
                }
                guard result.succeeded else {
                    throw DigitZipError.failed(result.isPasswordError
                        ? "“\(displayName)” needs its password to be changed." : result.errorSummary)
                }
                // 7zz writes a new file, leaving `kept` as the old version. (If it ever changed the
                // file in place instead, `kept` would be the new version too: no Undo then.)
                if ArchiveEditing.identity(of: archive)?.inode != ArchiveEditing.identity(of: kept)?.inode {
                    ArchiveEditing.copyMetadata(from: kept, to: archive)
                    registerUndo(actionName, previous: kept)
                    previous = nil
                }
                knownIdentity = ArchiveEditing.identity(of: archive)
                changed = true
            } catch is CancellationError {
            } catch {
                await showError("Couldn't change “\(displayName)”", error)
            }
            if let previous { versions.discard(previous) }
            cleanup?()
            endActivity()
            saveProgress.isHidden = true
            saveProgress.doubleValue = 0
            isSaving = false
            window?.toolbar?.validateVisibleItems()
            guard !Task.isCancelled else { return } // the window closed
            load(selecting: changed ? selection : nil, then: changed ? then : nil)
        }
    }

    /// 7zz needs room for a whole new copy of the archive (plus what's being added).
    private func checkFreeSpace() throws {
        guard let size = ArchiveEditing.identity(of: archive)?.size,
              let free = ArchiveEditing.freeSpace(near: archive), free < size + size / 20 else { return }
        throw DigitZipError.failed("""
            Changing “\(displayName)” needs about \(Self.shortBytes(size)) of free space while it's saved, \
            and only \(Self.shortBytes(free)) is free on that disk.
            """)
    }

    /// Before the first delete or replace in a 7z with large solid blocks (once per window).
    private func confirmLargeArchiveChange() async -> Bool {
        guard !hasWarnedAboutSize, let catalog, let window,
              let size = ArchiveEditing.largeSolidSize(archive: archive, catalog: catalog) else { return true }
        let alert = NSAlert()
        alert.messageText = "This may take a while"
        alert.informativeText = """
            “\(displayName)” (\(Self.shortBytes(size))) is a solid 7z archive, so deleting or \
            replacing files means recompressing large parts of it. That can take a minute or more. \
            The status bar shows progress, and closing the window stops it without changing anything.

            Undo keeps each earlier version until you close this window, so each change also uses \
            about \(Self.shortBytes(size)) of disk space until then.
            """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return false }
        hasWarnedAboutSize = true
        return true
    }

    private static func shortBytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
    }

    /// New files in a password-protected archive are encrypted with its password, so make sure
    /// DigitZip has the right one. False if the user cancels.
    private func unlockForNewFiles() async throws -> Bool {
        guard password == nil, let catalog,
              let sample = catalog.allFiles.filter(\.isEncrypted).min(by: { ($0.size ?? 0) < ($1.size ?? 0) })
        else { return true }
        var message = "“\(displayName)” is password-protected. Enter its password so the new files are encrypted the same way."
        while true {
            guard let entered = await askForPassword(message, button: "OK") else { return false }
            let result = try await SevenZip.run(["t", "-bd", "-spd", "-p\(entered)", "--", archive.path, sample.path])
            if result.succeeded {
                password = entered
                return true
            }
            guard result.isPasswordError else { throw DigitZipError.failed(result.errorSummary) }
            message = "That password didn't work for “\(displayName)”. Try again."
        }
    }

    // MARK: - Undo

    private func registerUndo(_ actionName: String, previous: URL) {
        editUndoManager.registerUndo(withTarget: self) { $0.restoreVersion(previous, actionName: actionName) }
        editUndoManager.setActionName(actionName)
    }

    /// Undo and Redo: swaps a kept version back in, keeping the current one for the way back.
    private func restoreVersion(_ version: URL, actionName: String) {
        guard ArchiveEditing.identity(of: archive) == knownIdentity else {
            forgetHistory()
            perform { [self] in
                await showError("Can't undo", DigitZipError.failed("“\(displayName)” was changed by another app since then."))
            }
            load()
            return
        }
        do {
            let current = try versions.keepCurrent()
            do {
                try versions.restore(version)
            } catch {
                versions.discard(current)
                throw error
            }
            knownIdentity = ArchiveEditing.identity(of: archive)
            registerUndo(actionName, previous: current) // goes on the Redo stack while undoing
            load()
        } catch {
            perform { [self] in await showError("Couldn't undo “\(actionName)”", error) }
        }
    }

    private func forgetHistory() {
        editUndoManager.removeAllActions()
        versions.discardAll()
    }

    /// Edit ▸ Undo / Redo use this. None while saving, so they're grayed out.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        isSaving ? nil : editUndoManager
    }

    /// Coming back to the window: if another app changed the archive, show what's there now.
    /// Undo can't go back past someone else's change, so the history is cleared.
    func windowDidBecomeKey(_ notification: Notification) {
        guard catalog != nil, !isSaving, let knownIdentity,
              ArchiveEditing.identity(of: archive) != knownIdentity else { return }
        forgetHistory()
        load()
    }
}
