import AppKit
import OpenToolboxCore
import SwiftUI
import UniformTypeIdentifiers

struct PlistToolView: View {
    @Environment(AppModel.self) private var model
    let tool: ToolDescriptor

    private enum OutputViewMode: String, CaseIterable, Identifiable {
        case xml
        case json

        var id: String { rawValue }
        var title: String {
            switch self {
            case .xml: "XML"
            case .json: "JSON"
            }
        }
    }

    @State private var rawInput = ""
    @State private var loadedFileURL: URL?
    @State private var loadedData: Data?
    @State private var result: PlistConversionResult?
    @State private var outputMode: OutputViewMode = .xml
    @State private var exportFormat: PlistExportFormat = .xml
    @State private var exportedURL: URL?
    @State private var error: String?
    @State private var isTargeted = false

    private var displayedOutput: String {
        guard let result else { return "" }
        return outputMode == .xml ? result.xmlString : result.jsonString
    }

    var body: some View {
        ToolPage(tool: tool) {
            HStack {
                Button(L("Open File…"), action: openFile)
                if let loadedFileURL {
                    Text(loadedFileURL.lastPathComponent)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let result {
                    Badge(text: result.detectedFormat.localizedTitle, tint: .blue)
                }
                Spacer()
                Button(L("Clear")) {
                    rawInput = ""
                    loadedFileURL = nil
                    loadedData = nil
                    result = nil
                    exportedURL = nil
                    error = nil
                }
                .disabled(rawInput.isEmpty && loadedData == nil)
            }

            HSplitView {
                Pane(L("Input")) {
                    if let loadedFileURL, result?.detectedFormat == .binary {
                        VStack(spacing: 8) {
                            Image(systemName: "doc.badge.gearshape")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text(loadedFileURL.lastPathComponent).fontWeight(.medium)
                            Text(L("Binary property list loaded (\(loadedData?.count ?? 0) bytes)."))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    } else {
                        CodeEditor(text: $rawInput)
                    }
                }
                .padding(.trailing, 8)

                Pane(L("Converted"), accessory: {
                    Picker(L("Format"), selection: $outputMode) {
                        ForEach(OutputViewMode.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 120)
                    CopyButton(text: displayedOutput)
                }) {
                    CodeOutput(text: displayedOutput, placeholder: L("XML or JSON output appears here"))
                }
                .padding(.leading, 8)
            }
            .background(
                isTargeted ? Color.accentColor.opacity(0.08) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .dropDestination(for: URL.self) { urls, _ in
                guard let first = urls.first, first.isFileURL else { return false }
                loadFile(first)
                return true
            } isTargeted: { isTargeted = $0 }

            if let error {
                ErrorMessage(text: error)
            }

            if result != nil {
                HStack {
                    Picker(L("Export format"), selection: $exportFormat) {
                        ForEach(PlistExportFormat.allCases) { item in
                            Text(item.localizedTitle).tag(item)
                        }
                    }
                    .fixedSize()

                    Button(L("Export File")) { exportResult() }
                        .buttonStyle(.borderedProminent)

                    Spacer()

                    if let exportedURL {
                        Label(L("Saved \(exportedURL.lastPathComponent)"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button(L("Show in Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting([exportedURL])
                        }
                    }
                }
            }
        }
        .onChange(of: rawInput) {
            if loadedFileURL != nil, result?.detectedFormat != .binary {
                loadedFileURL = nil
                loadedData = nil
            }
            convertTypedInput()
        }
    }

    private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.propertyList, .json, .xml, .item]
        panel.allowsMultipleSelection = false
        panel.prompt = L("Open")
        if panel.runModal() == .OK, let url = panel.url {
            loadFile(url)
        }
    }

    private func loadFile(_ url: URL) {
        exportedURL = nil
        error = nil
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let converted = try PlistTool.convert(data)
            loadedFileURL = url.standardizedFileURL
            loadedData = data
            result = converted
            if converted.detectedFormat != .binary, let text = String(data: data, encoding: .utf8) {
                rawInput = text
            } else {
                rawInput = ""
            }
        } catch {
            result = nil
            self.error = error.localizedDescription
        }
    }

    private func convertTypedInput() {
        exportedURL = nil
        if rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if loadedData == nil {
                result = nil
                error = nil
            }
            return
        }
        do {
            result = try PlistTool.convert(Data(rawInput.utf8))
            error = nil
        } catch {
            result = nil
            self.error = error.localizedDescription
        }
    }

    private func exportResult() {
        guard let result else { return }
        let baseName = loadedFileURL.map {
            ($0.lastPathComponent as NSString).deletingPathExtension
        } ?? "converted"
        do {
            exportedURL = try PlistTool.export(
                result,
                as: exportFormat,
                preferredBaseName: baseName,
                output: model.outputDirectory
            )
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
