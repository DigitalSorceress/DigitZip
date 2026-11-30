import Combine
import FinderSync
import SwiftUI

/// Shown when DigitZip is opened directly: is everything switched on, and preferences.
struct SettingsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text("DigitZip").font(.title2.bold())
                    Text("7-Zip-style archive tools for the Mac.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("About DigitZip") {
                    (NSApp.delegate as? AppDelegate)?.showAbout()
                }
            }
            TabView {
                GeneralSettings().tabItem { Text("General") }
                ArchiveSettings().tabItem { Text("Archives") }
            }
        }
        .padding(22)
        .frame(width: 580)
    }
}

/// Settings ▸ General: extension and engine status, menu style.
private struct GeneralSettings: View {
    @State private var extensionEnabled = FIFinderSyncController.isExtensionEnabled
    @AppStorage(MenuStyle.defaultsKey) private var menuStyle = MenuStyle.sevenZip
    @AppStorage(ArchiveEditing.skipDropConfirmationKey) private var skipDropConfirmation = false
    private let engine = SevenZip.executableURL
    private let refresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    statusRow(
                        ok: extensionEnabled,
                        title: "Finder extension",
                        detail: extensionEnabled
                            ? "On"
                            : "Off. Turn on DigitZip in System Settings to get the menu items."
                    )
                    if !extensionEnabled {
                        Button("Open Extension Settings…") {
                            FIFinderSyncController.showExtensionManagementInterface()
                        }
                        .padding(.leading, 26)
                    }
                    Divider()
                    statusRow(
                        ok: engine != nil,
                        title: "7-Zip engine",
                        detail: engine?.path ?? "Missing. Run: brew install sevenzip, then rebuild."
                    )
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Menu style:", selection: $menuStyle) {
                        ForEach(MenuStyle.allCases) { Text($0.settingsLabel).tag($0) }
                    }
                    .pickerStyle(.radioGroup)
                    .horizontalRadioGroupLayout()
                    Text("Wording in the archive window's menus: Properties, Copy To… and View (7-Zip), or Get Info, Extract To… and Quick Look (macOS). The 7-Zip style also shows shortcuts and grayed-out items in the right-click menu.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider().padding(.vertical, 4)
                    Toggle("Ask before adding files dragged into an archive", isOn: Binding(
                        get: { !skipDropConfirmation },
                        set: { skipDropConfirmation = !$0 }
                    ))
                    Text("Turned off by “Don't ask again” in that question; turn it back on here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text("Right-click in Finder and choose **DigitZip ▸** to open or extract archives, or add files to a zip or 7z.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .onReceive(refresh) { _ in
            extensionEnabled = FIFinderSyncController.isExtensionEnabled
        }
    }

    private func statusRow(ok: Bool, title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).bold()
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }
}

/// Settings ▸ Archives: what double-clicking does, and which formats DigitZip opens.
private struct ArchiveSettings: View {
    @AppStorage(DoubleClickAction.defaultsKey) private var doubleClick = DoubleClickAction.open
    @StateObject private var associations = FileAssociationsModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("When you double-click an archive:", selection: $doubleClick) {
                        ForEach(DoubleClickAction.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.radioGroup)
                    Text("For the formats DigitZip opens (below), Finder's Open With ▸ DigitZip, and archives dropped on DigitZip.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Open these with DigitZip").bold()
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 5) {
                        ForEach(associations.rows) { row in
                            GridRow {
                                Toggle(isOn: binding(for: row)) {
                                    Text(row.format.name)
                                }
                                .disabled(associations.isChanging || (row.usesDigitZip && row.alternative == nil))
                                .help(row.usesDigitZip && row.alternative == nil
                                      ? "No other app on this Mac can open these."
                                      : "")
                                Text(row.format.extensions)
                                    .foregroundStyle(.secondary)
                                Text(row.currentApp)
                                    .foregroundStyle(row.usesDigitZip ? .primary : .secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .gridColumnAlignment(.leading)
                            }
                        }
                    }
                    HStack {
                        Button("Use DigitZip for All") { Task { await associations.setAll(useDigitZip: true) } }
                        Button("Restore Archive Utility") { Task { await associations.setAll(useDigitZip: false) } }
                        if associations.isChanging { ProgressView().controlSize(.small) }
                    }
                    .disabled(associations.isChanging)
                    .padding(.top, 4)
                    if let error = associations.lastError {
                        Text(error).font(.callout).foregroundStyle(.red)
                    }
                    Text("The last column shows the app that opens each format now. Turning one off hands it back to Archive Utility, or another app that can open it. macOS asks you to confirm each file type, so Use DigitZip for All means about a dozen confirmations. iso disk images and jar files keep their usual apps; DigitZip is in their Open With menu.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            associations.refresh() // may have been changed in Finder's Get Info meanwhile
        }
    }

    private func binding(for row: FileAssociationsModel.Row) -> Binding<Bool> {
        Binding(
            get: { row.usesDigitZip },
            set: { newValue in Task { await associations.set(row.format, useDigitZip: newValue) } }
        )
    }
}
