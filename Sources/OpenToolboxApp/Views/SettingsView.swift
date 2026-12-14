import AppKit
import OpenToolboxCore
import SwiftUI

enum SettingsWindow {
    static let id = "settings"
}

struct SettingsButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(L("Settings…")) { openWindow(id: SettingsWindow.id) }
            .keyboardShortcut(",", modifiers: .command)
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(UpdateCenter.self) private var updates

    var body: some View {
        Form {
            QuickAccessSection()
            GeneralSettingsSection(model: model, loginItem: model.loginItem)

            Section {
                LabeledContent(L("Save results to")) {
                    HStack(spacing: 8) {
                        Text(model.outputBaseDirectory.path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                        Button(L("Choose…"), action: chooseOutputDirectory)
                            .fixedSize()
                        Button(L("Use Default")) { model.setOutputBaseDirectory(nil) }
                            .fixedSize()
                    }
                }
            } header: {
                Text(L("Output"))
            } footer: {
                Text(L("File tools never overwrite originals. Finder actions can also save copies beside the originals."))
            }

            if let root = model.engines.rootDirectory {
                Section(L("Engines")) {
                    LabeledContent(L("Location")) {
                        Text(root.path)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                LabeledContent(L("Network"), value: L("Offline by default"))
            } header: {
                Text(L("Privacy"))
            } footer: {
                Text(L("OpenToolbox stays offline unless you start a download or network action, or turn on automatic update checks."))
            }

            UpdateSettingsSection(updates: updates)
        }
        .formStyle(.grouped)
        .frame(minWidth: 500, idealWidth: 600, maxWidth: .infinity, minHeight: 420, idealHeight: 680, maxHeight: .infinity)
    }

    private func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Choose")
        if panel.runModal() == .OK, let url = panel.url {
            model.setOutputBaseDirectory(url)
        }
    }
}

private struct GeneralSettingsSection: View {
    @Bindable var model: AppModel
    let loginItem: LoginItem

    var body: some View {
        Section {
            Toggle(L("Show OpenToolbox in the menu bar"), isOn: $model.showsMenuBarExtra)
            Toggle(L("Open Quick Open from any app with \(GlobalHotKey.quickOpenLabel)"), isOn: $model.usesQuickOpenHotKey)
            if model.hotKeyUnavailable {
                ErrorMessage(text: L("\(GlobalHotKey.quickOpenLabel) is already used by another app."))
            }
            Toggle(
                L("Open OpenToolbox when you log in"),
                isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) })
            )
            .disabled(!loginItem.isSupported)
            if !loginItem.isSupported {
                Text(L("Available when OpenToolbox runs from its app bundle."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if loginItem.needsApproval {
                HStack {
                    Text(L("Allow OpenToolbox in System Settings → General → Login Items."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Open Login Items")) { loginItem.openSystemSettings() }
                }
            }
            if let error = loginItem.error {
                ErrorMessage(text: error)
            }
        } header: {
            Text(L("General"))
        } footer: {
            Text(L("When the menu bar icon is shown, closing the last window keeps OpenToolbox running there."))
        }
        .onAppear { loginItem.refresh() }
    }
}

private struct UpdateSettingsSection: View {
    @Bindable var updates: UpdateCenter

    var body: some View {
        Section {
            Toggle(L("Check for updates automatically"), isOn: $updates.checksAutomatically)
                .disabled(!updates.canCheck)
            Toggle(L("Download and install updates automatically"), isOn: $updates.installsAutomatically)
                .disabled(!updates.checksAutomatically || !updates.canInstall)
            Toggle(L("Include test builds"), isOn: $updates.receivesTestBuilds)
                .disabled(!updates.canCheck)
            if let reason = updates.unsupportedReason {
                Text(reason)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            LabeledContent(L("Last checked")) {
                HStack(spacing: 12) {
                    if let lastChecked = updates.lastChecked {
                        Text(lastChecked, format: .dateTime)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L("Never"))
                            .foregroundStyle(.secondary)
                    }
                    CheckForUpdatesButton(updates: updates)
                        .disabled(!updates.canCheck || updates.isBusy)
                }
            }
        } header: {
            Text(L("Updates"))
        } footer: {
            Text(L("When automatic checks are on, OpenToolbox checks GitHub daily without sending personal data; updates are verified by checksum and signature and install on restart or quit. Test builds are pre-releases and turning them off does not downgrade."))
        }
    }
}
