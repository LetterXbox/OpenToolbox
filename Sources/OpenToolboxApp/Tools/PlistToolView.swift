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
    @State private var loadedByteCount: Int?
    @State private var isProgrammaticEdit = false
    @State private var result: PlistConversionResult?
    @State private var outputMode: OutputViewMode = .xml
    @State private var exportFormat: PlistExportFormat = .xml
    @State private var exportedURL: URL?
    @State private var error: String?
    @State private var isWorking = false
    @State private var isTargeted = false
    @State private var convertTask: Task<Void, Never>?
    @State private var convertRequestID = UUID()

    private var displayedOutput: String {
        guard let result else { return "" }
        if outputMode == .xml {
            return result.xmlString ?? ""
        }
        return result.jsonString
    }

    var body: some View {
        ToolPage(tool: tool) {
            HStack {
                Button(L("Choose File…"), action: openFile)
                    .disabled(isWorking)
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
                if isWorking {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button(L("Clear")) {
                    convertTask?.cancel()
                    convertRequestID = UUID()
                    if !rawInput.isEmpty {
                        isProgrammaticEdit = true
                        rawInput = ""
                    }
                    loadedFileURL = nil
                    loadedByteCount = nil
                    result = nil
                    exportedURL = nil
                    error = nil
                    isWorking = false
                }
                .disabled(rawInput.isEmpty && loadedByteCount == nil)
            }

            HSplitView {
                Pane(L("Input")) {
                    if let loadedFileURL, result?.detectedFormat == .binary {
                        VStack(spacing: 8) {
                            Image(systemName: "doc.badge.gearshape")
                                .font(.largeTitle)
                                .foregroundStyle(.secondary)
                            Text(loadedFileURL.lastPathComponent).fontWeight(.medium)
                            Text(L("Binary property list loaded (\((loadedByteCount ?? 0).formatted()) bytes)."))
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
                    if outputMode == .xml, let nullPath = result?.plistIncompatibilityPath {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(
                                L("Property lists cannot store null (found at \(nullPath))."),
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .foregroundStyle(.orange)
                            Text(L("Switch to JSON to view or export this document without losing data."))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    } else {
                        CodeOutput(text: displayedOutput, placeholder: L("XML or JSON output appears here"))
                    }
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

            if let result {
                let exportBlockedByNull = exportFormat != .json && !result.supportsPlistOutput
                HStack {
                    Picker(L("Export format"), selection: $exportFormat) {
                        ForEach(PlistExportFormat.allCases) { item in
                            Text(item.localizedTitle).tag(item)
                        }
                    }
                    .fixedSize()

                    if exportBlockedByNull {
                        Button(L("Export File")) { exportResult(result) }
                            .buttonStyle(.bordered)
                            .disabled(true)
                        if let nullPath = result.plistIncompatibilityPath {
                            Label(
                                L("Unavailable for property lists (null at \(nullPath))."),
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                        }
                    } else {
                        Button(L("Export File")) { exportResult(result) }
                            .buttonStyle(.borderedProminent)
                    }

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
            if isProgrammaticEdit {
                isProgrammaticEdit = false
                return
            }
            loadedFileURL = nil
            loadedByteCount = nil
            scheduleTypedConversion(rawInput)
        }
        .onDisappear {
            convertRequestID = UUID()
            convertTask?.cancel()
            isWorking = false
        }
        .reportsActivity(isWorking)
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
        convertTask?.cancel()
        let requestID = UUID()
        convertRequestID = requestID
        isWorking = true
        loadedFileURL = nil
        loadedByteCount = nil
        result = nil
        exportedURL = nil
        error = nil

        convertTask = Task {
            defer {
                if convertRequestID == requestID { isWorking = false }
            }
            let outcome: Result<(Data, PlistConversionResult), any Error> = await runOffMain {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                return Result {
                    let data = try Data(contentsOf: url)
                    let converted = try PlistTool.convert(data)
                    return (data, converted)
                }
            }
            guard convertRequestID == requestID else { return }

            switch outcome {
            case .success(let (data, converted)):
                loadedFileURL = url.standardizedFileURL
                loadedByteCount = data.count
                result = converted
                if !converted.supportsPlistOutput {
                    outputMode = .json
                    exportFormat = .json
                }
                let nextText: String
                if converted.detectedFormat != .binary, let text = String(data: data, encoding: .utf8) {
                    nextText = text
                } else {
                    nextText = ""
                }
                if nextText != rawInput {
                    isProgrammaticEdit = true
                    rawInput = nextText
                }
            case .failure(let failure):
                loadedFileURL = nil
                loadedByteCount = nil
                result = nil
                self.error = failure.localizedDescription
            }
        }
    }

    private func scheduleTypedConversion(_ text: String) {
        convertTask?.cancel()
        let requestID = UUID()
        convertRequestID = requestID
        result = nil
        exportedURL = nil

        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            error = nil
            isWorking = false
            return
        }

        isWorking = true
        convertTask = Task {
            defer {
                if convertRequestID == requestID { isWorking = false }
            }
            guard await debounce() else { return }
            let outcome = await runOffMain { Result { try PlistTool.convert(Data(text.utf8)) } }
            guard convertRequestID == requestID else { return }
            switch outcome {
            case .success(let converted):
                result = converted
                error = nil
                if !converted.supportsPlistOutput {
                    outputMode = .json
                    exportFormat = .json
                }
            case .failure(let failure):
                result = nil
                error = failure.localizedDescription
            }
        }
    }

    private func exportResult(_ converted: PlistConversionResult) {
        let baseName = loadedFileURL.map {
            ($0.lastPathComponent as NSString).deletingPathExtension
        } ?? "converted"
        do {
            exportedURL = try PlistTool.export(
                converted,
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
