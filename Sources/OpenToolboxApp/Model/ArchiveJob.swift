import AppKit
import OpenToolboxCore

/// One compress or extract run, shared by the Zip & Unzip page and the windowless Finder actions.
@MainActor
struct ArchiveJob {
    static let toolID: ToolID = "files.archive"

    var compresses: Bool
    var files: [URL]
    var format: ArchiveFormat = .zip
    var level: ArchiveCompressionLevel = .balanced
    var excludeMacMetadata = false
    var archiveName = ""
    var password = ""
    var enclosesSingleFile = false
    let output: OutputDirectory
    let executable: URL

    func run(onSaved: (ArchiveExtractResult) -> Void) async throws {
        let accessed = files.map { ($0, $0.startAccessingSecurityScopedResource()) }
        defer {
            for (url, ok) in accessed where ok { url.stopAccessingSecurityScopedResource() }
        }
        if compresses {
            let saved = try await ArchiveTool.compress(
                files,
                archiveName: archiveName,
                format: format,
                level: level,
                excludeMacMetadata: excludeMacMetadata,
                password: format.supportsPassword && !password.isEmpty ? password : nil,
                executable: executable,
                output: output,
                tool: Self.toolID
            )
            onSaved(ArchiveExtractResult(output: saved, extractedFileCount: 0))
        } else {
            for archive in files {
                try Task.checkCancellation()
                onSaved(
                    try await ArchiveTool.extract(
                        archive,
                        password: password.isEmpty ? nil : password,
                        executable: executable,
                        output: output,
                        tool: Self.toolID,
                        encloseSingleFile: enclosesSingleFile
                    ))
            }
        }
    }
}

extension FinderRequest {
    /// Whether the action can run without asking anything first.
    func runsWithoutWindow(toolEnabled: Bool, engineInstalled: Bool) -> Bool {
        toolEnabled && engineInstalled && action != .options && commonFolder != nil
    }

    /// The part of the selection left after `completed` archives were extracted.
    func remaining(after completed: Int) -> FinderRequest {
        guard action == .extract else { return self }
        return FinderRequest(action: action, files: Array(files.dropFirst(completed))) ?? self
    }

    @MainActor
    func windowlessJob(model: AppModel, defaults: UserDefaults = .standard) -> ArchiveJob? {
        guard let tool = ToolCatalog.tool(ArchiveJob.toolID),
              runsWithoutWindow(
                toolEnabled: model.isEnabled(tool), engineInstalled: model.engines.allEnginesInstalled(for: tool)),
              let folder = commonFolder,
              let executable = model.engines.executableURL(for: EngineCatalog.sevenZipID)
        else { return nil }
        return ArchiveJob(
            compresses: action != .extract,
            files: files,
            format: action == .sevenZip ? .sevenZip : .zip,
            excludeMacMetadata: defaults.bool(forKey: ArchiveMetadataToggle.key),
            enclosesSingleFile: true,
            output: OutputDirectory(existingFolder: folder),
            executable: executable
        )
    }
}

/// Runs Finder archive requests without a window. A run that takes a while shows a temporary
/// menu bar item with a way to stop it.
@MainActor
final class WindowlessArchiveJobs: NSObject {
    private final class Entry {
        var task: Task<Void, Never>?
        var statusItem: NSStatusItem?
    }

    private var entries: [UUID: Entry] = [:]
    private let statusDelay: Duration
    private let reveal: ([URL]) -> Void

    var isEmpty: Bool { entries.isEmpty }

    init(
        statusDelay: Duration = .seconds(1),
        reveal: @escaping ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    ) {
        self.statusDelay = statusDelay
        self.reveal = reveal
    }

    /// `onEnd` receives the number of saved items and the error message, if the run failed.
    func start(_ job: ArchiveJob, onEnd: @escaping (_ completed: Int, _ failure: String?) -> Void) {
        let id = UUID()
        let entry = Entry()
        entries[id] = entry
        let status = Task { [weak self, statusDelay] in
            try? await Task.sleep(for: statusDelay)
            guard !Task.isCancelled else { return }
            self?.showStatus(for: id, job: job)
        }
        entry.task = Task {
            var saved: [URL] = []
            var failure: String?
            do {
                try await job.run { saved.append($0.output) }
            } catch {
                if !(error is CancellationError), !Task.isCancelled { failure = error.localizedDescription }
            }
            status.cancel()
            if let item = entry.statusItem { NSStatusBar.system.removeStatusItem(item) }
            entries[id] = nil
            if !saved.isEmpty { reveal(saved) }
            onEnd(saved.count, failure)
        }
    }

    /// Stops every run and waits for its engine and temporary files to be gone.
    func cancelAll() async {
        let tasks = entries.values.compactMap(\.task)
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
    }

    private func showStatus(for id: UUID, job: ArchiveJob) {
        guard let entry = entries[id] else { return }
        let name = job.files[0].lastPathComponent
        let title = switch (job.compresses, job.files.count) {
        case (true, 1): L("Compressing \(name)…")
        case (true, let count): L("Compressing \(count) items…")
        case (false, 1): L("Extracting \(name)…")
        case (false, let count): L("Extracting \(count) archives…")
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "ArchiveJob"
        item.isVisible = true
        item.button?.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: title)
        let menu = NSMenu()
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        let stop = menu.addItem(withTitle: L("Stop"), action: #selector(stop(_:)), keyEquivalent: "")
        stop.target = self
        stop.representedObject = id
        item.menu = menu
        entry.statusItem = item
    }

    @objc private func stop(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        entries[id]?.task?.cancel()
    }
}
