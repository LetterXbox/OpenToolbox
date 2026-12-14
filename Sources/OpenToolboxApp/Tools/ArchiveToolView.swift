import AppKit
import OpenToolboxCore
import SwiftUI
import UniformTypeIdentifiers

struct ArchiveMetadataToggle: View {
    static let key = "ArchiveExcludesMacMetadata"
    @Binding var isOn: Bool

    var body: some View {
        Toggle(L("Exclude Mac metadata"), isOn: $isOn)
            .help(L("Skip .DS_Store, __MACOSX, and any file or folder starting with ._ when compressing here or in Finder."))
    }
}

struct ArchiveToolView: View {
    enum Mode: Hashable { case extract, compress }

    @Environment(AppModel.self) private var model
    let tool: ToolDescriptor

    @State private var mode: Mode = .extract
    @State private var files: [URL] = []
    @State private var format: ArchiveFormat = .zip
    @State private var level: ArchiveCompressionLevel = .balanced
    @AppStorage(ArchiveMetadataToggle.key) private var excludeMacMetadata = false
    @State private var archiveName = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var savedURLs: [URL] = []
    @State private var summaryMessage: String?
    @State private var failure: String?
    @State private var task: Task<Void, Never>?

    let request: FinderRequest?
    @State private var started = false
    @State private var jobWindow: NSWindow?
    @State private var saveBesideOriginal = false

    init(tool: ToolDescriptor, request: FinderRequest? = nil) {
        self.tool = tool
        self.request = request
        guard let request else { return }
        _mode = State(initialValue: request.action == .extract ? .extract : .compress)
        _files = State(initialValue: request.files)
        _format = State(initialValue: request.action == .sevenZip ? .sevenZip : .zip)
        _saveBesideOriginal = State(initialValue: request.commonFolder != nil)
    }

    private var archiveTypes: [UTType] {
        var types: [UTType] = [.archive, .zip, .gzip, .bz2]
        for ext in ["7z", "rar", "tar", "xz", "tgz", "txz", "iso"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        return types
    }

    var body: some View {
        ToolPage(tool: tool, scrollable: true) {
            Picker(L("Action"), selection: $mode) {
                Text(L("Extract")).tag(Mode.extract)
                Text(L("Compress")).tag(Mode.compress)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 260)
            .onChange(of: mode) {
                files = []
                savedURLs = []
                summaryMessage = nil
                failure = nil
            }

            if mode == .extract {
                FileDropList(
                    files: $files,
                    allowedTypes: archiveTypes,
                    prompt: L("Drop ZIP, 7z, RAR, or TAR archives here")
                )
                OptionsGroup {
                    SecureField(L("Password (if encrypted)"), text: $password)
                }
            } else {
                FileDropList(
                    files: $files,
                    allowedTypes: [.item, .folder],
                    prompt: L("Drop files or folders"),
                    showsCount: true
                )
                OptionsGroup {
                    TextField(L("Archive name"), text: $archiveName, prompt: Text(L("Archive")))
                    Picker(L("Format"), selection: $format) {
                        Text(verbatim: "ZIP (.zip)").tag(ArchiveFormat.zip)
                        Text(verbatim: "7-Zip (.7z)").tag(ArchiveFormat.sevenZip)
                        Text(verbatim: "TAR (.tar)").tag(ArchiveFormat.tar)
                    }
                    Picker(L("Compression"), selection: $level) {
                        Text(L("Store (no compression)")).tag(ArchiveCompressionLevel.store)
                        Text(L("Fast")).tag(ArchiveCompressionLevel.fast)
                        Text(L("Balanced")).tag(ArchiveCompressionLevel.balanced)
                        Text(L("Maximum")).tag(ArchiveCompressionLevel.maximum)
                    }
                    if format.supportsPassword {
                        SecureField(L("Password (optional)"), text: $password)
                    }
                    ArchiveMetadataToggle(isOn: $excludeMacMetadata)
                }
            }

            if request != nil {
                Toggle(L("Save beside originals"), isOn: $saveBesideOriginal)
                    .disabled(FinderRequest.commonFolder(for: files) == nil)
                if !saveBesideOriginal || FinderRequest.commonFolder(for: files) == nil {
                    Text(model.outputBaseDirectory.path).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let failure { ErrorMessage(text: failure) }
        } footer: {
            ToolActionBar(
                isWorking: isWorking,
                buttonTitle: mode == .extract
                    ? (files.isEmpty
                        ? L("Extract Archives")
                        : (files.count == 1 ? L("Extract 1 Archive") : L("Extract \(files.count) Archives")))
                    : L("Create Archive"),
                disabled: files.isEmpty,
                savedURLs: savedURLs,
                savedMessage: summaryMessage,
                onRun: run,
                onStop: { task?.cancel() }
            )
        }
        .background {
            if request != nil { WindowReader { jobWindow = $0 } }
        }
        .onAppear {
            guard let request, !started else { return }
            started = true
            if request.action != .options, request.commonFolder != nil { run() }
        }
        .onDisappear { task?.cancel() }
        .reportsActivity(isWorking)
    }

    private func run() {
        guard let sevenZip = model.engines.executableURL(for: EngineCatalog.sevenZipID) else { return }
        let mode = self.mode, files = self.files, format = self.format, level = self.level
        let excludeMacMetadata = self.excludeMacMetadata
        let archiveName = self.archiveName, password = self.password
        let output = (saveBesideOriginal ? FinderRequest.commonFolder(for: files) : nil)
            .map { OutputDirectory(existingFolder: $0) } ?? model.outputDirectory
        let toolID = tool.id
        let enclose = request != nil && saveBesideOriginal

        isWorking = true
        savedURLs = []
        summaryMessage = nil
        failure = nil

        task = Task {
            defer { isWorking = false }
            let accessed = files.map { ($0, $0.startAccessingSecurityScopedResource()) }
            defer {
                for (url, ok) in accessed where ok { url.stopAccessingSecurityScopedResource() }
            }
            do {
                if mode == .extract {
                    var totalFiles = 0
                    for archive in files {
                        if Task.isCancelled { break }
                        let res = try await ArchiveTool.extract(
                            archive,
                            password: password.isEmpty ? nil : password,
                            executable: sevenZip,
                            output: output,
                            tool: toolID,
                            encloseSingleFile: enclose
                        )
                        savedURLs.append(res.output)
                        totalFiles += res.extractedFileCount
                        summaryMessage = L("Extracted \(totalFiles) files into \(savedURLs.count) item(s).")
                    }
                } else {
                    let saved = try await ArchiveTool.compress(
                        files,
                        archiveName: archiveName,
                        format: format,
                        level: level,
                        excludeMacMetadata: excludeMacMetadata,
                        password: format.supportsPassword && !password.isEmpty ? password : nil,
                        executable: sevenZip,
                        output: output,
                        tool: toolID
                    )
                    savedURLs = [saved]
                    summaryMessage = L("Saved \(saved.lastPathComponent)")
                }
                if request != nil, !Task.isCancelled, !savedURLs.isEmpty {
                    NSWorkspace.shared.activateFileViewerSelecting(savedURLs)
                    jobWindow?.close()
                }
            } catch is CancellationError {
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
