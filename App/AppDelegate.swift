import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let queue = JobQueue()
    private var window: NSWindow?
    private var addDialogs: [AddToArchiveWindowController] = []
    private var browsers: [ArchiveBrowserController] = []
    private var menuStyle = MenuStyle.current
    /// On a cold launch macOS hands over URLs before launching has finished. Windows shown
    /// then can't come to the front, so those requests wait here until it has.
    private var hasFinishedLaunching = false
    private var urlsOpenedDuringLaunch: [URL] = []
    private var quitTimer: Timer?

    /// Stay alive this long after the last job so back-to-back extractions start instantly.
    private let idleQuitDelay: TimeInterval = 30

    func applicationDidFinishLaunching(_ notification: Notification) {
        queue.onIdle = { [weak self] in self?.scheduleQuitIfIdle() }
        JobQueue.requestNotificationPermission()
        NSApp.mainMenu = MainMenu.build(style: menuStyle)
        // Rebuild the menu bar when Settings ▸ Menu style changes.
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, MenuStyle.current != self.menuStyle else { return }
                self.menuStyle = MenuStyle.current
                NSApp.mainMenu = MainMenu.build(style: self.menuStyle)
            }
        }

        // Opened directly (Finder, Spotlight, Xcode) rather than via a digitzip:// URL → show settings.
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if isDefaultLaunch { showSettings() }
        hasFinishedLaunching = true
        if !urlsOpenedDuringLaunch.isEmpty {
            let urls = urlsOpenedDuringLaunch
            urlsOpenedDuringLaunch = []
            application(NSApp, open: urls)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard hasFinishedLaunching else {
            urlsOpenedDuringLaunch += urls
            return
        }
        for url in urls {
            quitTimer?.invalidate()
            if url.isFileURL { // double-clicked, Open With ▸ DigitZip, or dropped on the app
                openFile(url)
                continue
            }
            switch DigitZipRequest(url: url) {
            case let .extract(mode, files):
                queue.enqueue(files.map { .extract(mode: mode, archive: $0) })
            case let .compress(format, files):
                queue.enqueue([.compress(format: format, items: files)])
            case let .addDialog(files):
                showAddToArchive(files)
            case let .examine(files):
                examine(files)
            case .about:
                showAbout()
            case nil:
                log.error("Ignoring unrecognized URL")
            }
        }
        scheduleQuitIfIdle()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Opening DigitZip (Finder, Dock, Spotlight) always shows Settings, even while an archive
        // window is open: there's no other obvious way to reach it.
        showSettings()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false // the queue decides when to quit
    }

    private func showSettings() {
        quitTimer?.invalidate()
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = "DigitZip"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func showAddToArchive(_ items: [URL]) {
        let controller = AddToArchiveWindowController(items: items) { [weak self] job in
            self?.queue.enqueue([.compressCustom(job)])
        }
        controller.onClose = { [weak self, weak controller] in
            self?.addDialogs.removeAll { $0 === controller }
            self?.scheduleQuitIfIdle()
        }
        addDialogs.append(controller)
        controller.present()
    }

    @objc func showAboutFromMenu(_ sender: Any?) {
        showAbout()
    }

    @objc func showSettingsFromMenu(_ sender: Any?) {
        showSettings()
    }

    // MARK: Archive browser

    /// An archive handed to DigitZip by Finder: do what Settings ▸ Archives says.
    private func openFile(_ url: URL) {
        switch DoubleClickAction.current {
        case .open: examine([url])
        case .extractToFolder: queue.enqueue([.extract(mode: .toFolder, archive: url)])
        case .extractHere: queue.enqueue([.extract(mode: .here, archive: url)])
        }
    }

    private func examine(_ archives: [URL]) {
        for archive in archives {
            openBrowser(archive: archive, displayName: nil, ownedTemporaryFolder: nil)
        }
    }

    /// While a browser window is open DigitZip is a regular app (Dock icon, menu bar,
    /// Command-Tab); after the last one closes it goes back to running in the background.
    private func openBrowser(archive: URL, displayName: String?, ownedTemporaryFolder: URL?) {
        quitTimer?.invalidate()
        let browser = ArchiveBrowserController(archive: archive, displayName: displayName,
                                               ownedTemporaryFolder: ownedTemporaryFolder, queue: queue)
        browser.onClose = { [weak self, weak browser] in
            guard let self else { return }
            browsers.removeAll { $0 === browser }
            if browsers.isEmpty { NSApp.setActivationPolicy(.accessory) }
            scheduleQuitIfIdle()
        }
        browser.onOpenNested = { [weak self] url, name, folder in
            self?.openBrowser(archive: url, displayName: name, ownedTemporaryFolder: folder)
        }
        if let previous = browsers.last?.window, let window = browser.window {
            window.setFrameTopLeftPoint(previous.cascadeTopLeft(from: NSPoint(x: previous.frame.minX, y: previous.frame.maxY)))
        }
        browsers.append(browser)
        NSApp.setActivationPolicy(.regular)
        browser.showWindow(nil)
        browser.window?.orderFrontRegardless()
        browser.load()
        // Come to the front even on a cold launch. The newer, cooperative NSApp.activate() is
        // refused then (a just-launched background app has no claim to the front), leaving the
        // window behind Finder, so this uses the older forced activation once the switch to
        // .regular has gone through. The user asked for this window, so taking focus is right.
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            browser.window?.makeKeyAndOrderFront(nil)
        }
    }

    func showAbout() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: AboutInfo.panelOptions)
        scheduleQuitIfIdle()
    }

    /// Quits once nothing is happening: no extraction running and no window (settings,
    /// About, alerts) on screen. Re-checks rather than quitting out from under a window.
    private func scheduleQuitIfIdle() {
        quitTimer?.invalidate()
        quitTimer = Timer.scheduledTimer(withTimeInterval: idleQuitDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.queue.isBusy || NSApp.windows.contains(where: \.isVisible) {
                    self.scheduleQuitIfIdle()
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }
}

extension AppDelegate: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { self.scheduleQuitIfIdle() }
    }
}
