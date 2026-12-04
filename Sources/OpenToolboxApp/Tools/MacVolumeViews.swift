import AppKit
import OpenToolboxCore
import SwiftUI
import UniformTypeIdentifiers

struct EjectDisksView: View {
    let tool: ToolDescriptor

    private struct Failure: Identifiable, Sendable {
        let volumeName: String
        let reason: String
        var id: String { "\(volumeName)-\(reason)" }
    }

    @State private var volumes: [MountedVolume] = []
    @State private var unmountedVolumes: [UnmountedVolume] = []
    @State private var unmountedError: String?
    @State private var pendingVolumes: [MountedVolume] = []
    @State private var failures: [Failure] = []
    @State private var statusMessage: String?
    @State private var confirmEject = false
    @State private var isWorking = false
    @State private var refreshTask: Task<Void, Never>?
    @State private var refreshRequestID = UUID()

    var body: some View {
        ToolPage(tool: tool) {
            Pane(L("Mounted volumes"), accessory: {
                if !volumes.isEmpty {
                    Button(L("Eject All"), systemImage: "eject") {
                        pendingVolumes = volumes
                        confirmEject = true
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isWorking)
                }
                Button(L("Refresh"), systemImage: "arrow.clockwise") { refresh() }
                    .disabled(isWorking)
            }) {
                if volumes.isEmpty {
                    Text(L("No ejectable or external volumes are mounted.")).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(volumes) { volume in
                                HStack(spacing: 10) {
                                    Image(systemName: "externaldrive")
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(volume.name).fontWeight(.medium)
                                        Text(volume.url.path).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if let bytes = volume.capacityBytes {
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                                            .foregroundStyle(.secondary)
                                    }
                                    Button(L("Unmount")) { unmount(volume) }
                                        .disabled(isWorking)
                                    Button(L("Eject")) { eject([volume]) }
                                        .disabled(isWorking)
                                }
                            }
                        }
                    }
                }
            }

            Pane(L("Unmounted external volumes")) {
                if let unmountedError {
                    ErrorMessage(text: unmountedError)
                }
                if unmountedVolumes.isEmpty && unmountedError == nil {
                    Text(L("No unmounted external volumes found.")).foregroundStyle(.secondary)
                } else if !unmountedVolumes.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(unmountedVolumes) { volume in
                                HStack(spacing: 10) {
                                    Image(systemName: "externaldrive.badge.minus")
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(volume.name).fontWeight(.medium)
                                        HStack(spacing: 6) {
                                            Text(volume.deviceIdentifier).font(.caption.monospaced())
                                            if let content = volume.content {
                                                Text("· \(content)").font(.caption)
                                            }
                                        }
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if let bytes = volume.sizeBytes {
                                        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                                            .foregroundStyle(.secondary)
                                    }
                                    if volume.canMount {
                                        Button(L("Mount")) { mount(volume) }
                                            .disabled(isWorking)
                                    } else {
                                        Badge(text: L("No UUID"), tint: .secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if isWorking {
                ProgressView().controlSize(.small)
            }

            if let statusMessage, failures.isEmpty {
                StatusMessage(.success, text: statusMessage)
            } else if !failures.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(failures) { failure in
                            ErrorMessage(text: L("\(failure.volumeName): \(failure.reason)"))
                        }
                    }
                }
                .frame(maxHeight: 120)
            }
        }
        .onAppear { refresh() }
        .onDisappear {
            refreshRequestID = UUID()
            refreshTask?.cancel()
        }
        .confirmationDialog(L("Eject the listed volumes?"), isPresented: $confirmEject, titleVisibility: .visible) {
            Button(L("Eject All"), role: .destructive) { eject(pendingVolumes) }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Close files on these volumes before continuing."))
        }
        .reportsActivity(isWorking)
    }

    private func refresh() {
        volumes = MountedVolume.ejectCandidates(from: MountedVolume.mounted())
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        refreshTask?.cancel()
        let requestID = UUID()
        refreshRequestID = requestID
        unmountedError = nil
        refreshTask = Task {
            do {
                let loaded = try await DiskVolumeManager.unmountedExternalVolumes()
                guard refreshRequestID == requestID else { return }
                unmountedVolumes = loaded
                unmountedError = nil
            } catch is CancellationError {
            } catch {
                guard refreshRequestID == requestID else { return }
                unmountedError = error.localizedDescription
            }
        }
    }

    private func eject(_ selected: [MountedVolume]) {
        guard !isWorking else { return }
        isWorking = true
        failures = []
        statusMessage = nil
        Task {
            defer { isWorking = false }
            failures = await Task.detached(priority: .userInitiated) {
                Self.ejectSelected(selected)
            }.value
            refresh()
            if failures.isEmpty {
                statusMessage = selected.count == 1
                    ? L("Ejected \(selected[0].name).")
                    : L("Selected volumes are no longer mounted.")
            }
        }
    }

    private func unmount(_ volume: MountedVolume) {
        guard !isWorking else { return }
        isWorking = true
        failures = []
        statusMessage = nil
        Task {
            defer { isWorking = false }
            do {
                try await DiskVolumeManager.unmount(volume)
                statusMessage = L("Unmounted \(volume.name).")
            } catch {
                failures = [Failure(volumeName: volume.name, reason: error.localizedDescription)]
            }
            refresh()
        }
    }

    private func mount(_ volume: UnmountedVolume) {
        guard !isWorking else { return }
        isWorking = true
        failures = []
        statusMessage = nil
        Task {
            defer { isWorking = false }
            do {
                try await DiskVolumeManager.mount(volume)
                statusMessage = L("Mounted \(volume.name).")
            } catch {
                failures = [Failure(volumeName: volume.name, reason: error.localizedDescription)]
            }
            refresh()
        }
    }

    private nonisolated static func ejectSelected(_ selected: [MountedVolume]) -> [Failure] {
        selected.compactMap { volume in
            guard let current = MountedVolume.mounted().first(where: { $0.url == volume.url }) else { return nil }
            guard current == volume, !MountedVolume.ejectCandidates(from: [current]).isEmpty else {
                return Failure(volumeName: volume.name, reason: L("The mounted volume changed. Refresh and try again."))
            }
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
                return nil
            } catch {
                return Failure(volumeName: volume.name, reason: error.localizedDescription)
            }
        }
    }
}

struct QuarantineHelperView: View {
    let tool: ToolDescriptor

    private struct FileRow: Identifiable, Sendable {
        let url: URL
        let status: QuarantineStatus?
        let inspection: QuarantineInspection?
        let error: String?

        var id: URL { url }

        var isQuarantined: Bool {
            if case .present? = status { return true }
            return false
        }
    }

    @State private var files: [FileRow] = []
    @State private var isImporting = false
    @State private var isTargeted = false
    @State private var isWorking = false
    @State private var importError: String?

    var body: some View {
        ToolPage(tool: tool) {
            StatusMessage(
                .warning,
                text: L("Removing quarantine bypasses macOS’s first-open checks for downloaded items. Only remove it from items you trust.")
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .surfaceCard(padding: 10)

            DropZone(isEmpty: true, isTargeted: isTargeted, minHeight: 96) {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                    Text(L("Drop files here"))
                        .foregroundStyle(.secondary)
                    Button(L("Choose Files…")) { isImporting = true }
                        .disabled(isWorking)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                let fileURLs = urls.filter { $0.isFileURL }
                guard !fileURLs.isEmpty, !isWorking else { return false }
                inspect(fileURLs)
                return true
            } isTargeted: { isTargeted = $0 }

            if let importError {
                ErrorMessage(text: importError)
            }
            if isWorking {
                ProgressView().controlSize(.small).accessibilityLabel(L("Working with files"))
            }
            if !files.isEmpty {
                Pane(L("Files"), accessory: {
                    Button(L("Clear")) { files = [] }
                        .disabled(isWorking)
                    Button(L("Remove Quarantine from All")) {
                        removeQuarantine(from: files.filter(\.isQuarantined))
                    }
                    .disabled(isWorking || !files.contains(where: { $0.isQuarantined }))
                }) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(files) { row in
                                fileRow(row)
                            }
                        }
                    }
                }
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): inspect(urls)
            case .failure(let error): importError = error.localizedDescription
            }
        }
        .reportsActivity(isWorking)
    }

    private func fileRow(_ row: FileRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(row.url.lastPathComponent, systemImage: "doc")
                    .fontWeight(.medium)
                Spacer()
                if row.isQuarantined {
                    Badge(text: L("Quarantined"), tint: .orange)
                    Button(L("Remove Quarantine")) { removeQuarantine(from: [row]) }
                        .disabled(isWorking)
                } else if row.status == .absent {
                    Badge(text: L("No quarantine attribute"), tint: .green)
                } else if row.error != nil {
                    Button(L("Inspect Again")) { inspect([row.url]) }
                        .disabled(isWorking)
                }
            }
            Text(row.url.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if let error = row.error {
                ErrorMessage(text: error)
            }
            switch row.status {
            case .present(let record)?:
                if let record {
                    MetricsGrid(items: quarantineRows(for: record))
                } else {
                    Text(L("The quarantine attribute has an unrecognized format.")).foregroundStyle(.secondary)
                }
            default:
                EmptyView()
            }
        }
        .surfaceCard()
    }

    private func quarantineRows(for record: QuarantineRecord) -> [MetricsGrid.Row] {
        let agent = record.agentName ?? L("Unavailable")
        let date = record.date?.formatted(date: .abbreviated, time: .shortened) ?? L("Unavailable")
        let flags = String(record.flags, radix: 16, uppercase: true)
        var rows: [MetricsGrid.Row] = [
            .init(id: 0, label: L("Agent"), value: agent),
            .init(id: 1, label: L("Date added"), value: date),
            .init(id: 2, label: L("Flags"), value: "0x" + flags, monospaced: true),
        ]
        if let eventID = record.eventID {
            rows.append(.init(id: 3, label: L("Event ID"), value: eventID, copyValue: eventID, monospaced: true))
        }
        return rows
    }

    private func inspect(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        updateFiles {
            var seen: Set<URL> = []
            return urls.filter { seen.insert($0).inserted }.map { Self.inspectFile($0) }
        }
    }

    private func removeQuarantine(from rows: [FileRow]) {
        guard !rows.isEmpty else { return }
        updateFiles {
            rows.compactMap { row in
                guard let inspection = row.inspection else { return nil }
                return Self.inspectFile(row.url, removing: inspection)
            }
        }
    }

    private func updateFiles(_ work: @escaping @Sendable () -> [FileRow]) {
        guard !isWorking else { return }
        isWorking = true
        importError = nil
        Task {
            defer { isWorking = false }
            let rows = await Task.detached(priority: .userInitiated) { work() }.value
            for row in rows {
                if let index = files.firstIndex(where: { $0.id == row.id }) {
                    files[index] = row
                } else {
                    files.append(row)
                }
            }
        }
    }

    private nonisolated static func inspectFile(_ url: URL, removing: QuarantineInspection? = nil) -> FileRow {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            if let removing {
                try QuarantineAttribute.remove(at: url, matching: removing)
                return FileRow(url: url, status: .absent, inspection: nil, error: nil)
            }
            let inspection = try QuarantineAttribute.inspect(at: url)
            return FileRow(url: url, status: inspection.status, inspection: inspection, error: nil)
        } catch {
            return FileRow(url: url, status: nil, inspection: nil, error: error.localizedDescription)
        }
    }
}
