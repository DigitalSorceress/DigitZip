import AppKit
import OSLog
import UserNotifications

let log = Logger(subsystem: "com.digitalsorceress.DigitZip", category: "jobs")

/// "__MACOSX" folders and "._name" files: macOS metadata that other systems store as separate
/// files. Extraction leaves them out.
enum MacJunk {
    static func isJunk(_ name: String) -> Bool {
        name == "__MACOSX" || name.hasPrefix("._")
    }

    /// Removes junk anywhere inside `folder` for which `shouldRemove` (given the path relative
    /// to `folder`) is true. Uses readdir because FileManager's listings hide "._name" files.
    static func remove(inside folder: URL, where shouldRemove: (String) -> Bool = { _ in true }) {
        func walk(_ directory: URL, _ prefix: String) {
            guard let handle = opendir(directory.path) else { return }
            var children: [(name: String, isFolder: Bool)] = []
            while let entry = readdir(handle) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                if name == "." || name == ".." { continue }
                children.append((name, Int32(entry.pointee.d_type) == DT_DIR))
            }
            closedir(handle)
            for child in children {
                let relative = prefix.isEmpty ? child.name : prefix + "/" + child.name
                let url = directory.appendingPathComponent(child.name)
                if isJunk(child.name) {
                    if shouldRemove(relative) { try? FileManager.default.removeItem(at: url) }
                } else if child.isFolder {
                    walk(url, relative)
                }
            }
        }
        walk(folder, "")
    }
}

/// Extract To… / Extract All… from the archive browser.
struct ArchiveExtraction {
    let archive: URL
    /// The name to show, e.g. "photos.zip" (differs from the file name for nested archives).
    let displayName: String
    /// Full paths inside the archive; empty means everything.
    let paths: [String]
    /// The folder inside the archive the browser was showing. Items keep their path relative to
    /// it: extracting "docs/a.txt" while looking at "docs" gives "a.txt", like 7-Zip's Copy To.
    let basePath: String
    let destination: URL
    let password: String?
    /// Told about a password that worked, so the browser doesn't ask again.
    let onPasswordAccepted: @MainActor (String) -> Void
}

/// Test Archive from the archive browser.
struct ArchiveTest {
    let archive: URL
    let displayName: String
    let password: String?
    let onPasswordAccepted: @MainActor (String) -> Void
}

/// Runs extract and compress jobs one at a time, asking the user only when it has to
/// (password, or files that already exist).
@MainActor
final class JobQueue {
    enum Job {
        case extract(mode: ExtractMode, archive: URL)
        case compress(format: ArchiveFormat, items: [URL])
        case compressCustom(CustomCompression)
        case extractItems(ArchiveExtraction)
        case test(ArchiveTest)

        /// Heading in the progress window.
        var progressTitle: String {
            switch self {
            case let .extract(_, archive):
                "Extracting “\(archive.lastPathComponent)”"
            case let .compress(format, items):
                "Creating “\(ArchiveTypes.newArchiveBaseName(for: items)).\(format.fileExtension)”"
            case let .compressCustom(job):
                "\(FileManager.default.fileExists(atPath: job.archive.path) ? "Updating" : "Creating") “\(job.archive.lastPathComponent)”"
            case let .extractItems(job):
                "Extracting from “\(job.displayName)”"
            case let .test(job):
                "Testing “\(job.displayName)”"
            }
        }

        var logDescription: String {
            switch self {
            case let .compressCustom(job): "add to archive \(job.archive.lastPathComponent) (\(job.items.count) item(s))"
            case let .extract(mode, archive): "extract (\(mode.rawValue)) \(archive.lastPathComponent)"
            case let .compress(format, items): "compress \(items.count) item(s) to \(format.rawValue)"
            case let .extractItems(job): "extract \(job.paths.isEmpty ? "all" : "\(job.paths.count) item(s)") from \(job.displayName)"
            case let .test(job): "test \(job.displayName)"
            }
        }
    }

    private enum Outcome {
        /// `title` and `detail` are used for the notification, e.g. "Extracted “a.zip”" / "Into “a/”".
        case done(title: String, detail: String)
        case canceled
        /// Shown in an alert even when it went fine (Test Archive: the user wants to see the result).
        case report(title: String, message: String)
        /// `title` is the alert heading, e.g. "Couldn't extract “a.zip”".
        case failed(title: String, message: String)
    }

    private var pending: [Job] = []
    private var outcomes: [Outcome] = []
    private(set) var isBusy = false
    var onIdle: (() -> Void)?

    private let progress = ProgressPanelController()
    private var currentTask: Task<Outcome, Never>?

    init() {
        progress.onCancel = { [weak self] in self?.cancelAll() }
    }

    /// Stops the running job (7zz exits cleanly, partial output is cleaned up) and drops the rest
    /// of the queue.
    func cancelAll() {
        guard isBusy else { return }
        log.info("Cancel requested; dropping \(self.pending.count) queued job(s)")
        pending.removeAll()
        progress.markCanceling()
        currentTask?.cancel()
    }

    /// Passed to 7zz runs that should drive the progress window.
    private var progressHandler: SevenZip.ProgressHandler {
        { [weak self] update in
            DispatchQueue.main.async { self?.progress.update(update) }
        }
    }

    private let noPassword = SevenZip.noPassword

    func enqueue(_ jobs: [Job]) {
        log.info("Queued \(jobs.count) job(s), busy: \(self.isBusy)")
        pending += jobs
        guard !isBusy else { return }
        isBusy = true
        Task { await drain() }
    }

    private func drain() async {
        // Only ever awaits extraction work and the user's answers to prompts, never the
        // notification system, so a stuck notification request can't wedge the queue.
        var number = 0
        while !pending.isEmpty {
            let job = pending.removeFirst()
            number += 1
            let total = number + pending.count
            log.info("Starting \(job.logDescription, privacy: .public)")
            progress.begin(title: job.progressTitle, position: total > 1 ? "\(number) of \(total)" : nil)
            // Each job runs in its own Task so Cancel can stop it (and the 7zz it's running).
            let task = Task { () -> Outcome in
                switch job {
                case let .extract(mode, archive): await self.extract(archive, mode: mode)
                case let .compress(format, items): await self.compress(items, format: format)
                case let .compressCustom(job): await self.compressCustom(job)
                case let .extractItems(job): await self.extractItems(job)
                case let .test(job): await self.test(job)
                }
            }
            currentTask = task
            let outcome = await task.value
            currentTask = nil
            switch outcome {
            case let .failed(title, message):
                log.error("\(title, privacy: .public): \(message, privacy: .public)")
                showError(title: title, message: message)
            case let .done(title, _):
                log.info("\(title, privacy: .public)")
            case let .report(title, message):
                log.info("\(title, privacy: .public)")
                showReport(title: title, message: message)
            case .canceled:
                log.info("Canceled")
            }
            outcomes.append(outcome)
        }
        progress.end()
        let finished = outcomes
        outcomes = []
        isBusy = false
        Task { await Self.notifySuccesses(finished) }
        onIdle?()
    }

    /// Ask for notification permission up front (at launch) so it never interrupts a job.
    static func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, error in
            log.info("Notification permission granted: \(granted), error: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Extract

    private func extract(_ archive: URL, mode: ExtractMode) async -> Outcome {
        let name = archive.lastPathComponent
        let failureTitle = "Couldn't extract “\(name)”"
        var stagingFolder: URL? // removed if the job fails or is canceled
        let parent = archive.deletingLastPathComponent()
        let isTarball = ArchiveTypes.isTarball(archive)

        do {
            // 1. Look inside: find out whether it needs a password and what it will create.
            var password: String?
            var listing = try await list(archive, isTarball: isTarball, password: nil)
            if listing == nil || listing!.hasEncryptedEntries {
                guard let entered = try await askForWorkingPassword(archive) else { return .canceled }
                password = entered
                listing = try await list(archive, isTarball: isTarball, password: entered)
            }
            guard let listing else { return .failed(title: failureTitle, message: "Couldn't read the archive.") }

            // 2. Decide where it goes and how to handle existing files.
            //    "Extract to folder" unpacks into a hidden staging folder first, then moves the
            //    result into place, so a half-finished folder never shows up in Finder.
            let extractInto: URL
            var overwriteSwitch = "-aoa" // overwrite (only matters for Extract Here)
            switch mode {
            case .toFolder:
                extractInto = parent.appendingPathComponent(".DigitZip-\(UUID().uuidString)", isDirectory: true)
                stagingFolder = extractInto
            case .here:
                extractInto = parent
                let conflicts = listing.topLevelNames.filter {
                    FileManager.default.fileExists(atPath: parent.appendingPathComponent($0).path)
                }
                if !conflicts.isEmpty {
                    switch askAboutConflicts(archive: name, conflicts: conflicts) {
                    case .keepBoth: overwriteSwitch = "-aou" // auto-rename extracted copies
                    case .replace: overwriteSwitch = "-aoa"
                    case .skip: overwriteSwitch = "-aos"
                    case .cancel: return .canceled
                    }
                }
            }

            // 3. Extract.
            let passwordSwitch = password.map { "-p\($0)" } ?? noPassword
            let extractOptions = ["-o\(extractInto.path)", overwriteSwitch, "-y", "-bd", "-xr!__MACOSX", "-xr!._*"]
            let result: ProcessResult
            if isTarball {
                // Progress comes from the decompression stage (share of the .gz/.xz read so far).
                result = try await SevenZip.pipeline([
                    ["x", "-so", "-bd", passwordSwitch, "--", archive.path],
                    ["x", "-si", "-ttar"] + extractOptions,
                ], progressStage: 0, onProgress: progressHandler)
            } else {
                result = try await SevenZip.run(["x", passwordSwitch] + extractOptions + ["--", archive.path],
                                                onProgress: progressHandler)
            }

            guard result.succeeded else {
                if let stagingFolder { try? FileManager.default.removeItem(at: stagingFolder) }
                return .failed(title: failureTitle, message: result.errorSummary)
            }

            // 4. For "Extract to folder", move the staged result into place.
            guard mode == .toFolder else {
                return .done(title: "Extracted “\(name)”", detail: "Into this folder")
            }
            let destination = uniqueFolder(in: parent, named: ArchiveTypes.baseName(archive))
            do {
                try moveStagedContents(from: extractInto, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: extractInto)
                throw error
            }
            return .done(title: "Extracted “\(name)”", detail: "Into “\(destination.lastPathComponent)/”")
        } catch {
            if let stagingFolder { try? FileManager.default.removeItem(at: stagingFolder) }
            if error is CancellationError { return .canceled }
            return .failed(title: failureTitle, message: error.localizedDescription)
        }
    }

    // MARK: - Extract from the archive browser

    /// Extracts the chosen items into a hidden staging folder inside the destination, then
    /// moves them into place (asking about anything that already exists).
    private func extractItems(_ job: ArchiveExtraction) async -> Outcome {
        let fileManager = FileManager.default
        let failureTitle = "Couldn't extract from “\(job.displayName)”"
        let staging = job.destination.appendingPathComponent(".DigitZip-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }

        do {
            try fileManager.createDirectory(at: job.destination, withIntermediateDirectories: true)
            let commands = { (password: String?) in
                ArchiveCommands.extract(job.archive, paths: job.paths, into: staging, password: password)
            }
            guard let (result, _) = try await runAskingForPassword(
                job.displayName, password: job.password, button: "Extract",
                onAccepted: job.onPasswordAccepted, beforeRetry: { try? fileManager.removeItem(at: staging) },
                commands: commands
            ) else { return .canceled }
            guard result.succeeded else { return .failed(title: failureTitle, message: result.errorSummary) }

            // Work out the top-level names to move, relative to the folder the browser showed.
            let source = job.basePath.isEmpty ? staging : staging.appendingPathComponent(job.basePath, isDirectory: true)
            let relativePaths = job.paths.map { path in
                job.basePath.isEmpty || !path.hasPrefix(job.basePath + "/") ? path : String(path.dropFirst(job.basePath.count + 1))
            }
            var names: [String] = []
            if job.paths.isEmpty {
                names = ((try? fileManager.contentsOfDirectory(atPath: source.path)) ?? []).sorted()
            } else {
                for path in relativePaths {
                    let name = String(path.split(separator: "/").first ?? Substring(path))
                    if !names.contains(name) { names.append(name) }
                }
            }
            removeMacJunk(in: source, names: names, keeping: Set(relativePaths))
            names = names.filter { fileManager.fileExists(atPath: source.appendingPathComponent($0).path) }

            let conflicts = names.filter { fileManager.fileExists(atPath: job.destination.appendingPathComponent($0).path) }
            var choice = ConflictChoice.replace
            if !conflicts.isEmpty {
                choice = askAboutConflicts(archive: job.displayName, conflicts: conflicts)
                if choice == .cancel { return .canceled }
            }
            var moved = 0
            for name in names {
                let from = source.appendingPathComponent(name)
                var to = job.destination.appendingPathComponent(name)
                if fileManager.fileExists(atPath: to.path) {
                    switch choice {
                    case .keepBoth: to = uniqueItem(in: job.destination, named: name)
                    case .replace: try fileManager.trashItem(at: to, resultingItemURL: nil)
                    case .skip, .cancel: continue
                    }
                }
                try fileManager.moveItem(at: from, to: to)
                moved += 1
            }
            let what = job.paths.isEmpty ? "“\(job.displayName)”" : "\(moved) item\(moved == 1 ? "" : "s") from “\(job.displayName)”"
            return .done(title: "Extracted \(what)", detail: "Into “\(job.destination.lastPathComponent)”")
        } catch {
            if error is CancellationError { return .canceled }
            return .failed(title: failureTitle, message: error.localizedDescription)
        }
    }

    /// Removes "__MACOSX" folders and "._name" files (macOS metadata other systems store as
    /// separate files), unless the user picked that exact item.
    private func removeMacJunk(in folder: URL, names: [String], keeping picked: Set<String>) {
        for name in names {
            let top = folder.appendingPathComponent(name)
            if MacJunk.isJunk(name) {
                if !picked.contains(name) { try? FileManager.default.removeItem(at: top) }
                continue
            }
            MacJunk.remove(inside: top) { !picked.contains(name + "/" + $0) }
        }
    }

    /// "name 2.ext" (files) or "name 2" (folders) if "name" is taken.
    private func uniqueItem(in directory: URL, named name: String) -> URL {
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path, isDirectory: &isFolder)
        let ext = (name as NSString).pathExtension
        if isFolder.boolValue || ext.isEmpty { return uniqueFolder(in: directory, named: name) }
        return uniqueFile(in: directory, named: (name as NSString).deletingPathExtension, extension: ext)
    }

    // MARK: - Test

    private func test(_ job: ArchiveTest) async -> Outcome {
        do {
            guard let (result, _) = try await runAskingForPassword(
                job.displayName, password: job.password, button: "Test",
                onAccepted: job.onPasswordAccepted, beforeRetry: {},
                commands: { ArchiveCommands.test(job.archive, password: $0) }
            ) else { return .canceled }
            guard result.succeeded else {
                return .failed(title: "“\(job.displayName)” has errors", message: result.errorSummary)
            }
            // "Files: 2", "Size: 136210"… from 7zz's summary.
            let summary = result.output.split(whereSeparator: \.isNewline)
                .filter { ["Folders:", "Files:", "Size:", "Compressed:"].contains(where: $0.hasPrefix) }
                .joined(separator: "\n")
            let warnings = result.status == 1 ? "Warnings:\n\(result.errorSummary)\n\n" : ""
            return .report(title: result.status == 1 ? "“\(job.displayName)” tested with warnings" : "No errors found in “\(job.displayName)”",
                           message: warnings + summary)
        } catch {
            if error is CancellationError { return .canceled }
            return .failed(title: "Couldn't test “\(job.displayName)”", message: error.localizedDescription)
        }
    }

    /// Runs 7zz; if it fails for want of the right password, asks for one and tries again.
    /// Returns nil if the user cancels the password prompt.
    private func runAskingForPassword(
        _ displayName: String, password: String?, button: String,
        onAccepted: @MainActor (String) -> Void, beforeRetry: () -> Void,
        commands: (String?) -> [[String]]
    ) async throws -> (ProcessResult, String?)? {
        var password = password
        var message = "“\(displayName)” is password-protected."
        while true {
            let result = try await SevenZip.pipeline(commands(password), progressStage: 0, onProgress: progressHandler)
            if !result.isPasswordError {
                if result.succeeded, let password { onAccepted(password) }
                return (result, password)
            }
            beforeRetry()
            if password != nil { message = "That password didn't work for “\(displayName)”. Try again." }
            guard let entered = promptForPassword(message: message, button: button) else { return nil }
            password = entered
        }
    }

    // MARK: - Compress

    /// Creates "name.zip" / "name.7z" next to the items. Like extraction, it writes to a hidden
    /// staging file and renames it into place, so a half-written archive never appears and
    /// an existing archive is never overwritten ("name 2.zip" instead).
    private func compress(_ items: [URL], format: ArchiveFormat) async -> Outcome {
        guard let first = items.first else { return .canceled }
        let parent = first.deletingLastPathComponent()
        let baseName = ArchiveTypes.newArchiveBaseName(for: items)
        let failureTitle = "Couldn't create “\(baseName).\(format.fileExtension)”"
        let staging = parent.appendingPathComponent(".DigitZip-\(UUID().uuidString).\(format.fileExtension)")

        do {
            let result = try await SevenZip.run(
                ["a", format.sevenZipTypeSwitch, "-y", "-bd", "-xr!.DS_Store", "-xr!._*", "-xr!__MACOSX",
                 "--", staging.path] + items.map(\.path),
                onProgress: progressHandler
            )
            guard result.succeeded else {
                try? FileManager.default.removeItem(at: staging)
                return .failed(title: failureTitle, message: result.errorSummary)
            }
            let destination = uniqueFile(in: parent, named: baseName, extension: format.fileExtension)
            try FileManager.default.moveItem(at: staging, to: destination)
            let detail = items.count == 1 ? "From “\(first.lastPathComponent)”" : "From \(items.count) items"
            return .done(title: "Created “\(destination.lastPathComponent)”", detail: detail)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            if error is CancellationError { return .canceled }
            return .failed(title: failureTitle, message: error.localizedDescription)
        }
    }

    /// Lists the archive's contents. Returns nil if a password is needed to read it at all.
    private func list(_ archive: URL, isTarball: Bool, password: String?) async throws -> ArchiveListing? {
        let passwordSwitch = password.map { "-p\($0)" } ?? noPassword
        let result: ProcessResult
        if isTarball {
            result = try await SevenZip.pipeline([
                ["x", "-so", "-bd", passwordSwitch, "--", archive.path],
                ["l", "-si", "-ttar", "-slt", "-ba"],
            ])
        } else {
            result = try await SevenZip.run(["l", "-slt", "-ba", passwordSwitch, "--", archive.path])
        }
        if result.succeeded { return ArchiveListing(parsing: result.output) }
        if result.isPasswordError { return nil }
        throw DigitZipError.failed(result.errorSummary)
    }

    /// Prompts until the user enters a password that passes `7zz t`, or cancels.
    private func askForWorkingPassword(_ archive: URL) async throws -> String? {
        var message = "“\(archive.lastPathComponent)” is password-protected."
        while true {
            guard let password = promptForPassword(message: message) else { return nil }
            let test = try await SevenZip.run(["t", "-p\(password)", "-bd", "--", archive.path],
                                              onProgress: progressHandler)
            if test.succeeded { return password }
            guard test.isPasswordError else { throw DigitZipError.failed(test.errorSummary) }
            message = "That password didn't work for “\(archive.lastPathComponent)”. Try again."
        }
    }

    /// Smart folder: if the archive held exactly one folder (e.g. "Holiday Photos/"), that folder
    /// *becomes* the destination instead of being nested inside another one with the same name.
    /// Otherwise (loose files, several items) the staging folder itself becomes the destination.
    private func moveStagedContents(from staging: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        let items = try fileManager.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { $0.lastPathComponent != ".DS_Store" }
        let soleFolder = items.count == 1
            && (try? items[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        if soleFolder {
            try fileManager.moveItem(at: items[0], to: destination)
            try fileManager.removeItem(at: staging)
            log.info("Smart folder: used the archive's single folder “\(items[0].lastPathComponent, privacy: .public)”")
        } else {
            try fileManager.moveItem(at: staging, to: destination)
        }
    }

    private func uniqueFolder(in directory: URL, named name: String) -> URL {
        var candidate = directory.appendingPathComponent(name, isDirectory: true)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(name) \(number)", isDirectory: true)
            number += 1
        }
        return candidate
    }

    /// Add to Archive…: runs 7zz with the dialog's options straight onto the chosen archive.
    /// If that archive already exists, 7-Zip updates it per the update mode (it writes a temp file
    /// and swaps it in itself). If it's new and something fails, partial output is removed.
    private func compressCustom(_ job: CustomCompression) async -> Outcome {
        let fileManager = FileManager.default
        let archive = job.archive
        let name = archive.lastPathComponent
        let existed = fileManager.fileExists(atPath: archive.path)
            || fileManager.fileExists(atPath: archive.path + ".001")
        let failureTitle = "Couldn't \(existed ? "update" : "create") “\(name)”"
        let started = Date()

        do {
            let result = try await SevenZip.run(job.arguments, onProgress: progressHandler)
            guard result.succeeded else {
                if !existed { removePartialOutput(of: archive, createdAfter: started) }
                return .failed(title: failureTitle, message: result.errorSummary)
            }
            var detail = job.items.count == 1 ? "From “\(job.items[0].lastPathComponent)”" : "From \(job.items.count) items"
            if job.settings.trashOriginals {
                let notTrashed = job.items.filter { (try? fileManager.trashItem(at: $0, resultingItemURL: nil)) == nil }
                detail += notTrashed.isEmpty
                    ? " · originals moved to Trash"
                    : " · couldn't move \(notTrashed.count) original(s) to Trash"
            }
            return .done(title: "\(existed ? "Updated" : "Created") “\(name)”", detail: detail)
        } catch {
            // When updating an existing archive, 7-Zip leaves it untouched if stopped.
            if !existed { removePartialOutput(of: archive, createdAfter: started) }
            if error is CancellationError { return .canceled }
            return .failed(title: failureTitle, message: error.localizedDescription)
        }
    }

    /// Removes "name.7z" and split volumes "name.7z.001", "name.7z.002"… written during a failed run.
    private func removePartialOutput(of archive: URL, createdAfter start: Date) {
        let directory = archive.deletingLastPathComponent()
        let prefix = archive.lastPathComponent
        let candidates = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for url in candidates {
            let fileName = url.lastPathComponent
            let isVolume = fileName.hasPrefix(prefix + ".") && Int(fileName.dropFirst(prefix.count + 1)) != nil
            guard fileName == prefix || isVolume,
                  let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  created >= start.addingTimeInterval(-1)
            else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func uniqueFile(in directory: URL, named name: String, extension ext: String) -> URL {
        var candidate = directory.appendingPathComponent("\(name).\(ext)")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(name) \(number).\(ext)")
            number += 1
        }
        return candidate
    }

    // MARK: - Asking and telling the user

    private enum ConflictChoice { case keepBoth, replace, skip, cancel }

    private func askAboutConflicts(archive: String, conflicts: [String]) -> ConflictChoice {
        progress.suspend()
        defer { progress.resume() }
        let shown = conflicts.prefix(5).map { "• \($0)" }.joined(separator: "\n")
        let more = conflicts.count > 5 ? "\n…and \(conflicts.count - 5) more" : ""
        let alert = NSAlert()
        alert.messageText = "Some items from “\(archive)” already exist here"
        alert.informativeText = shown + more
        alert.addButton(withTitle: "Keep Both")
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Skip Existing")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .keepBoth
        case .alertSecondButtonReturn: return .replace
        case .alertThirdButtonReturn: return .skip
        default: return .cancel
        }
    }

    private func promptForPassword(message: String, button: String = "Extract") -> String? {
        progress.suspend()
        defer { progress.resume() }
        let alert = NSAlert()
        alert.messageText = "Password Required"
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func showReport(title: String, message: String) {
        progress.suspend()
        defer { progress.resume() }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }

    private func showError(title: String, message: String) {
        progress.suspend()
        defer { progress.resume() }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }

    private static func notifySuccesses(_ outcomes: [Outcome]) async {
        let finished = outcomes.compactMap { outcome -> (title: String, detail: String)? in
            if case let .done(title, detail) = outcome { return (title, detail) }
            return nil
        }
        guard !finished.isEmpty else { return }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            log.info("Notifications not allowed (status \(settings.authorizationStatus.rawValue)); skipping")
            return
        }

        let content = UNMutableNotificationContent()
        if finished.count == 1 {
            content.title = finished[0].title
            content.body = finished[0].detail
        } else {
            content.title = "DigitZip finished \(finished.count) tasks"
            content.body = finished.map(\.title).joined(separator: "\n")
        }
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
