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
            HStack {
                Picker(L("Category"), selection: $mode) {
                    ForEach(Mode.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260)
                .disabled(isWorking)

                TextField(
                    mode == .fileTypes ? L("Extension (e.g. md, json, mkv)") : L("Scheme (e.g. http, mailto, ssh)"),
                    text: $customInput
                )
                .textFieldStyle(.roundedBorder)
                .disabled(isWorking)
                .onSubmit {
                    if !isWorking { inspectCurrentInput() }
                }

                Button(L("Inspect")) { inspectCurrentInput() }
                    .disabled(customInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(presets) { preset in
                        let selected = inspection?.target == preset.target
                        Button {
                            selectPreset(preset)
                        } label: {
                            Text("\(preset.localizedTitle) (\(preset.target.displayLabel))")
                        }
                        .buttonStyle(.bordered)
                        .tint(selected ? .accentColor : nil)
                        .disabled(isWorking)
                    }
                }
            }

            if let message {
                Label(message, systemImage: "checkmark.circle").foregroundStyle(.green)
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
                                .frame(width: 40, height: 40)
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
                        .padding(10)
                        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        Text(L("No default application is assigned.")).foregroundStyle(.secondary)
                    }
                }

                Pane(L("Available applications"), accessory: {
                    Button(L("Choose Other App…"), action: chooseOtherApp)
                        .disabled(isWorking)
                }) {
                    if inspection.candidates.isEmpty {
                        Text(L("No registered applications found.")).foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(inspection.candidates) { app in
                                    let isCurrent = app.url == inspection.currentDefault?.url
                                    HStack(spacing: 10) {
                                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                            .resizable()
                                            .frame(width: 28, height: 28)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(app.name).fontWeight(.medium)
                                            Text(app.url.path)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer()
                                        if isCurrent {
                                            Badge(text: L("Default"), tint: .green)
                                        } else {
                                            Button(L("Set as Default")) {
                                                applyDefault(app.url, for: inspection.target)
                                            }
                                            .disabled(isWorking)
                                        }
                                    }
                                    .padding(8)
                                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }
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
