import AppKit
import OpenToolboxCore
import SwiftUI
import UniformTypeIdentifiers

struct WelcomeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 84, height: 84)
                .accessibilityHidden(true)
            Text(L("Welcome to OpenToolbox"))
                .font(.title.bold())
            Text(L("Press ⌘K to find a tool, or browse the Tool Catalog."))
            Divider()
            Label(L("Quick Access in Finder"), systemImage: "folder")
                .font(.headline)
            Text(L("You can add individual commands to compress or extract files when you right-click. All Finder actions are off by default."))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("Choose Actions…")) {
                    dismiss()
                    openWindow(id: SettingsWindow.id)
                }
                Spacer()
                Button(L("Continue")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 8)
        }
        .frame(width: 380)
        .padding(28)
    }
}

struct QuickAccessSection: View {
    @Environment(AppModel.self) private var model
    @State private var showingWelcome = false
    @State private var pending: FinderAction?
    @AppStorage(ArchiveMetadataToggle.key) private var excludeMacMetadata = false

    var body: some View {
        let actions = model.finderActions
        Section {
            if let tool = ToolCatalog.tool("files.archive") {
                ForEach(FinderAction.allCases) { action in
                    Toggle(action.title, isOn: Binding(
                        get: { actions.installed.contains(action) },
                        set: { enabled in
                            if enabled && (!model.isEnabled(tool) || !model.engines.allEnginesInstalled(for: tool)) {
                                pending = action
                            } else {
                                actions.set(action, enabled: enabled)
                            }
                        }
                    ))
                    .disabled(!isRunningFromAppBundle)
                }
                .alert(L("Enable Zip & Unzip?"), isPresented: Binding(
                    get: { pending != nil }, set: { if !$0 { pending = nil } }
                ), presenting: pending) { action in
                    Button(L("Enable")) {
                        model.setEnabled(true, for: tool)
                        actions.set(action, enabled: true)
                    }
                    Button(L("Cancel"), role: .cancel) {}
                } message: { _ in
                    Text(L("This action uses Zip & Unzip. If 7-Zip is missing, you’ll be asked to download it when you use the action."))
                }
            }
            if actions.installed.contains(where: { $0 != .extract }) {
                ArchiveMetadataToggle(isOn: $excludeMacMetadata)
            }
            if let error = actions.error { ErrorMessage(text: error) }
            if !isRunningFromAppBundle {
                Text(L("Finder actions require the installed OpenToolbox app."))
            }
            DisclosureGroup(L("Open archives on double-click")) {
                ForEach(["zip", "7z", "rar", "tar"], id: \.self) { ext in
                    ArchiveHandlerRow(ext: ext)
                }
            }
            .disabled(!isRunningFromAppBundle)
            Button(L("Show Welcome…")) { showingWelcome = true }
        } header: {
            Text(L("Quick Access in Finder"))
        } footer: {
            if actions.installed.isEmpty {
                Text(L("Add only the actions you want. Turning one off moves its workflow to the Trash."))
            } else {
                Text(L("Right-click a file in Finder. If an action isn’t listed directly, look under Services."))
            }
        }
        .onAppear { actions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            actions.refresh()
        }
        .sheet(isPresented: $showingWelcome) { WelcomeView() }
    }
}

private struct ArchiveHandlerRow: View {
    let ext: String
    @State private var inspection: DefaultAppInspection?
    @State private var error: String?
    @State private var changing = false

    var body: some View {
        LabeledContent(ext.uppercased()) {
            Menu(inspection?.currentDefault?.name ?? L("Choose App…")) {
                ForEach(inspection?.candidates ?? []) { app in
                    Button(app.name) { change(to: app.url) }
                }
                if inspection?.candidates.contains(where: { $0.url == Bundle.main.bundleURL }) == false {
                    Button(L("OpenToolbox")) { change(to: Bundle.main.bundleURL) }
                }
                Divider()
                Button(L("Other…")) {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.application]
                    if panel.runModal() == .OK, let url = panel.url { change(to: url) }
                }
            }
            .disabled(changing)
            .frame(maxWidth: 240)
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        if let error { ErrorMessage(text: error) }
    }

    private func refresh() {
        do { inspection = try DefaultApps.inspect(.fileExtension(ext)) }
        catch { self.error = error.localizedDescription }
    }

    private func change(to url: URL) {
        changing = true
        error = nil
        Task {
            defer { changing = false }
            do {
                try await DefaultApps.setDefault(applicationURL: url, for: .fileExtension(ext))
                refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
}
