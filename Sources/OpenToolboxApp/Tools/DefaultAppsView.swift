import AppKit
import OpenToolboxCore
import SwiftUI
import UniformTypeIdentifiers

struct DefaultAppsView: View {
    let tool: ToolDescriptor

    private enum Mode: String, CaseIterable, Identifiable {
        case fileTypes
        case urlSchemes

        var id: String { rawValue }
        var title: String {
            switch self {
            case .fileTypes: L("File Types")
            case .urlSchemes: L("URL Schemes")
            }
        }
    }

    @State private var mode: Mode = .fileTypes
    @State private var customInput = "md"
    @State private var inspection: DefaultAppInspection?
    @State private var isWorking = false
    @State private var message: String?
    @State private var error: String?

    private var presets: [DefaultAppPreset] {
        mode == .fileTypes ? DefaultApps.commonFileTypes : DefaultApps.commonURLSchemes
    }

    var body: some View {
        ToolPage(tool: tool) {
            HStack(spacing: 8) {
                Picker(L("Category"), selection: $mode) {
                    ForEach(Mode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 240)
                .disabled(isWorking)

                TextField(
                    mode == .fileTypes ? L("Extension") : L("Scheme"),
                    text: $customInput,
                    prompt: Text(verbatim: mode == .fileTypes ? "md, json, mkv" : "http, mailto, ssh")
                )
                .textFieldStyle(.roundedBorder)
                .disabled(isWorking)
                .onSubmit {
                    if !isWorking { inspectCurrentInput() }
                }

                Menu(L("Presets")) {
                    ForEach(presets) { preset in
                        Button("\(preset.localizedTitle) (\(preset.target.displayLabel))") {
                            selectPreset(preset)
                        }
                    }
                }
                .fixedSize()
                .disabled(isWorking)

                Button(L("Inspect")) { inspectCurrentInput() }
                    .disabled(customInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
            }

            if let message {
                StatusMessage(.success, text: message)
            }
            if let error {
                ErrorMessage(text: error)
            }

            if let inspection {
                Pane(L("Current default for \(inspection.target.displayLabel)"), accessory: {
                    if let uti = inspection.contentTypeIdentifier {
                        Text(uti).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }) {
                    if let current = inspection.currentDefault {
                        HStack(spacing: 12) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: current.url.path))
                                .resizable()
                                .frame(width: 36, height: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(current.name).font(.headline)
                                    if let version = current.version {
                                        Text(version).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Text(current.bundleIdentifier ?? current.url.path)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            Spacer()
                            Button(L("Show in Finder")) {
                                NSWorkspace.shared.activateFileViewerSelecting([current.url])
                            }
                        }
                        .surfaceCard(padding: 10)
                    } else {
                        Text(L("No default application is assigned.")).foregroundStyle(.secondary)
                    }
                }

                Pane(L("Available applications"), count: inspection.candidates.count, accessory: {
                    Button(L("Choose Other App…"), action: chooseOtherApp)
                        .disabled(isWorking)
                }) {
                    if inspection.candidates.isEmpty {
                        Text(L("No registered applications found.")).foregroundStyle(.secondary)
                    } else {
                        Table(of: DefaultAppCandidate.self) {
                            TableColumn(L("Application")) { app in
                                HStack(spacing: 8) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                        .resizable()
                                        .frame(width: 20, height: 20)
                                    Text(app.name)
                                        .fontWeight(.medium)
                                        .lineLimit(1)
                                }
                            }
                            .width(min: 140, ideal: 200)

                            TableColumn(L("Location")) { app in
                                Text(app.url.path)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(app.url.path)
                            }

                            TableColumn(L("Action")) { app in
                                let isCurrent = app.url == inspection.currentDefault?.url
                                HStack {
                                    Spacer(minLength: 0)
                                    if isCurrent {
                                        Badge(text: L("Default"), tint: .green)
                                    } else {
                                        Button(L("Set as Default")) {
                                            applyDefault(app.url, for: inspection.target)
                                        }
                                        .controlSize(.small)
                                        .disabled(isWorking)
                                    }
                                }
                            }
                            .width(min: 110, ideal: 120, max: 140)
                        } rows: {
                            ForEach(inspection.candidates) { app in
                                let isCurrent = app.url == inspection.currentDefault?.url
                                TableRow(app)
                                    .contextMenu {
                                        if !isCurrent {
                                            Button(L("Set as Default")) {
                                                applyDefault(app.url, for: inspection.target)
                                            }
                                            .disabled(isWorking)
                                        }
                                        Button(L("Show in Finder")) {
                                            NSWorkspace.shared.activateFileViewerSelecting([app.url])
                                        }
                                    }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: UITokens.cornerRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: UITokens.cornerRadius)
                                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65))
                        )
                    }
                }
            }
        }
        .onAppear {
            if inspection == nil, let first = presets.first {
                selectPreset(first)
            }
        }
        .onChange(of: mode) {
            guard !isWorking else { return }
            message = nil
            error = nil
            if let first = presets.first {
                selectPreset(first)
            }
        }
        .reportsActivity(isWorking)
    }

    private func selectPreset(_ preset: DefaultAppPreset) {
        guard !isWorking else { return }
        switch preset.target {
        case .fileExtension(let ext): customInput = ext
        case .urlScheme(let scheme): customInput = scheme
        }
        inspect(preset.target)
    }

    private func inspectCurrentInput() {
        guard !isWorking else { return }
        let target: DefaultAppTarget = switch mode {
        case .fileTypes: .fileExtension(customInput)
        case .urlSchemes: .urlScheme(customInput)
        }
        inspect(target)
    }

    private func inspect(_ target: DefaultAppTarget) {
        message = nil
        error = nil
        do {
            inspection = try DefaultApps.inspect(target)
        } catch {
            inspection = nil
            self.error = error.localizedDescription
        }
    }

    private func chooseOtherApp() {
        guard !isWorking, let target = inspection?.target else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L("Set Default")
        if panel.runModal() == .OK, let url = panel.url {
            applyDefault(url, for: target)
        }
    }

    private func applyDefault(_ appURL: URL, for target: DefaultAppTarget) {
        guard !isWorking else { return }
        isWorking = true
        message = nil
        error = nil
        Task {
            defer { isWorking = false }
            do {
                try await DefaultApps.setDefault(applicationURL: appURL, for: target)
                if inspection?.target == target {
                    inspection = try DefaultApps.inspect(target)
                }
                let appName = DefaultApps.candidate(for: appURL).name
                message = L("Set \(appName) as the default for \(target.displayLabel).")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
