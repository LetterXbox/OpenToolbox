import AppKit
import OpenToolboxCore
import SwiftUI

struct FileMetadataView: View {
    let tool: ToolDescriptor

    private enum Tab: String, CaseIterable, Identifiable {
        case metadata
        case cleanup

        var id: String { rawValue }
        var title: String {
            switch self {
            case .metadata: L("Inspect File")
            case .cleanup: L("USB & Folder Cleanup")
            }
        }
    }

    private enum InspectState {
        case idle
        case loading(URL)
        case loaded(FileMetadataInspection)
        case failed(url: URL, message: String)

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }

        var targetURL: URL? {
            switch self {
            case .idle: nil
            case .loading(let url), .failed(let url, _): url
            case .loaded(let value): value.url
            }
        }
    }

    private enum CleanupState {
        case idle
        case scanning(URL)
        case scanned(FolderCleanupScan)
        case failed(url: URL, message: String)

        var isScanning: Bool {
            if case .scanning = self { return true }
            return false
        }

        var scan: FolderCleanupScan? {
            if case .scanned(let value) = self { return value }
            return nil
        }

        var targetURL: URL? {
            switch self {
            case .idle: nil
            case .scanning(let url), .failed(let url, _): url
            case .scanned(let value): value.rootURL
            }
        }
    }

    private struct PendingAttrRemoval: Identifiable {
        let name: String
        let inspection: FileMetadataInspection
        var id: String { name }
    }

    @State private var tab: Tab = .metadata
    @State private var inspectState: InspectState = .idle
    @State private var spotlightEntries: [SpotlightAttributeEntry] = []
    @State private var spotlightQuery = ""
    @State private var isLoadingSpotlight = false
    @State private var spotlightError: String?
    @State private var pendingRemoval: PendingAttrRemoval?
    @State private var metadataMessage: String?
    @State private var metadataError: String?
    @State private var isTargetedFile = false
    @State private var inspectTask: Task<Void, Never>?
    @State private var inspectRequestID = UUID()

    @State private var cleanupState: CleanupState = .idle
    @State private var isCleaning = false
    @State private var cleanupMessage: String?
    @State private var cleanupWarning: String?
    @State private var cleanupError: String?
    @State private var confirmAppleDouble = false
    @State private var confirmDSStore = false
    @State private var isTargetedFolder = false
    @State private var cleanupTask: Task<Void, Never>?
    @State private var cleanupRequestID = UUID()
    @State private var cleanupOperationID = UUID()

    private var filteredSpotlight: [SpotlightAttributeEntry] {
        let needle = spotlightQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return spotlightEntries }
        return spotlightEntries.filter {
            $0.key.lowercased().contains(needle) || $0.value.lowercased().contains(needle)
        }
    }

    var body: some View {
        ToolPage(tool: tool) {
            Picker(L("Mode"), selection: $tab) {
                ForEach(Tab.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 320)

            if tab == .metadata {
                metadataContent
            } else {
                cleanupContent
            }
        }
        .onDisappear {
            inspectRequestID = UUID()
            cleanupRequestID = UUID()
            cleanupOperationID = UUID()
            inspectTask?.cancel()
            cleanupTask?.cancel()
            if inspectState.isLoading { inspectState = .idle }
            if cleanupState.isScanning { cleanupState = .idle }
            isLoadingSpotlight = false
        }
        .confirmationDialog(
            L("Remove extended attribute “\(pendingRemoval?.name ?? "")”?"),
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { target in
            Button(L("Remove"), role: .destructive) { removeAttribute(target) }
            Button(L("Cancel"), role: .cancel) {}
        }
        .confirmationDialog(
            appleDoubleConfirmTitle(count: cleanupState.scan?.appleDoubleFiles.count ?? 0),
            isPresented: $confirmAppleDouble,
            titleVisibility: .visible
        ) {
            Button(L("Merge & Clean"), role: .destructive) { cleanAppleDouble() }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Sidecars that cannot be merged onto a matching file are preserved."))
        }
        .confirmationDialog(
            dsStoreConfirmTitle(count: cleanupState.scan?.dsStoreFiles.count ?? 0),
            isPresented: $confirmDSStore,
            titleVisibility: .visible
        ) {
            Button(L("Delete .DS_Store"), role: .destructive) { removeDSStores() }
            Button(L("Cancel"), role: .cancel) {}
        }
        .reportsActivity(inspectState.isLoading || isLoadingSpotlight || cleanupState.isScanning || isCleaning)
    }

    @ViewBuilder
    private var metadataContent: some View {
        let targetURL = inspectState.targetURL
        HStack(spacing: 12) {
            if let targetURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: targetURL.path))
                    .resizable()
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(targetURL.lastPathComponent).font(.headline)
                    Text(targetURL.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                Image(systemName: "doc.text.magnifyingglass").font(.title2).foregroundStyle(.secondary)
                Text(L("Drop a file or folder to inspect")).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("Choose…"), action: chooseFileOrFolder)
                .disabled(inspectState.isLoading)
            if let targetURL {
                Button(L("Refresh"), systemImage: "arrow.clockwise") { inspectFile(targetURL) }
                    .disabled(inspectState.isLoading)
            }
        }
        .padding(12)
        .background(
            (isTargetedFile ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06)),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard let first = urls.first, first.isFileURL else { return false }
            inspectFile(first)
            return true
        } isTargeted: { isTargetedFile = $0 }

        if let metadataMessage {
            Label(metadataMessage, systemImage: "checkmark.circle").foregroundStyle(.green)
        }
        if let metadataError {
            ErrorMessage(text: metadataError)
        }

        switch inspectState {
        case .idle:
            EmptyView()
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(_, let message):
            ErrorMessage(text: message)
        case .loaded(let inspection):
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Pane(L("BSD file flags")) {
                        HStack(spacing: 20) {
                            Toggle(
                                L("Hidden in Finder"),
                                isOn: Binding(
                                    get: { inspection.flags.isHidden },
                                    set: { toggleHidden($0, inspection: inspection) }
                                )
                            )
                            Toggle(
                                L("Locked (immutable)"),
                                isOn: Binding(
                                    get: { inspection.flags.isImmutable },
                                    set: { toggleImmutable($0, inspection: inspection) }
                                )
                            )
                        }
                    }

                    Pane(L("Extended attributes"), accessory: {
                        Badge(text: L("\(inspection.attributes.count)"), tint: .secondary)
                    }) {
                        if inspection.attributes.isEmpty {
                            Text(L("No extended attributes on this item.")).foregroundStyle(.secondary)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(inspection.attributes) { attr in
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(attr.name).font(.callout.monospaced()).fontWeight(.medium)
                                                .textSelection(.enabled)
                                            Badge(
                                                text: ByteCountFormatter.string(
                                                    fromByteCount: Int64(attr.byteCount), countStyle: .file
                                                ),
                                                tint: .secondary
                                            )
                                            Spacer()
                                            if !attr.preview.isEmpty {
                                                InlineCopyButton(text: attr.preview)
                                            }
                                            Button(L("Remove")) {
                                                pendingRemoval = PendingAttrRemoval(
                                                    name: attr.name, inspection: inspection
                                                )
                                            }
                                            .disabled(inspection.flags.isImmutable)
                                        }
                                        if !attr.preview.isEmpty {
                                            Text(attr.preview)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                                .textSelection(.enabled)
                                        }
                                    }
                                    .padding(8)
                                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }
                    }

                    Pane(L("Spotlight metadata"), accessory: {
                        if isLoadingSpotlight {
                            ProgressView().controlSize(.small)
                        } else {
                            Badge(text: L("\(spotlightEntries.count)"), tint: .secondary)
                        }
                    }) {
                        if let spotlightError {
                            ErrorMessage(text: spotlightError)
                        } else if spotlightEntries.isEmpty && !isLoadingSpotlight {
                            Text(L("No Spotlight metadata available.")).foregroundStyle(.secondary)
                        } else {
                            if spotlightEntries.count > 6 {
                                TextField(L("Filter metadata"), text: $spotlightQuery)
                                    .textFieldStyle(.roundedBorder)
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(filteredSpotlight) { entry in
                                    HStack(alignment: .top, spacing: 12) {
                                        Text(entry.key)
                                            .font(.caption.monospaced())
                                            .textSelection(.enabled)
                                        Spacer()
                                        Text(entry.value)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .multilineTextAlignment(.trailing)
                                            .textSelection(.enabled)
                                    }
                                    .padding(6)
                                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var cleanupContent: some View {
        let targetURL = cleanupState.targetURL
        HStack(spacing: 12) {
            if let targetURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: targetURL.path))
                    .resizable()
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(targetURL.lastPathComponent).font(.headline)
                    Text(targetURL.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                Image(systemName: "externaldrive.badge.checkmark").font(.title2).foregroundStyle(.secondary)
                Text(L("Drop a folder or external drive to scan for ._* and .DS_Store files"))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("Choose Folder…"), action: chooseCleanupFolder)
                .disabled(cleanupState.isScanning || isCleaning)
            if let targetURL {
                Button(L("Rescan"), systemImage: "arrow.clockwise") { scanCleanup(targetURL) }
                    .disabled(cleanupState.isScanning || isCleaning)
            }
        }
        .padding(12)
        .background(
            (isTargetedFolder ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06)),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard !isCleaning, let first = urls.first, first.isFileURL else { return false }
            scanCleanup(first)
            return true
        } isTargeted: { isTargetedFolder = $0 }

        if let cleanupMessage {
            Label(cleanupMessage, systemImage: "checkmark.circle").foregroundStyle(.green)
        }
        if let cleanupWarning {
            Label(cleanupWarning, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.callout)
        }
        if let cleanupError {
            ErrorMessage(text: cleanupError)
        }

        switch cleanupState {
        case .idle:
            EmptyView()
        case .scanning:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(_, let message):
            ErrorMessage(text: message)
        case .scanned(let scan):
            HStack(spacing: 10) {
                Button(L("Merge & Clean ._* (\(scan.appleDoubleFiles.count))")) {
                    confirmAppleDouble = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(scan.appleDoubleFiles.isEmpty || isCleaning)

                Button(L("Delete .DS_Store (\(scan.dsStoreFiles.count))")) {
                    confirmDSStore = true
                }
                .disabled(scan.dsStoreFiles.isEmpty || isCleaning)

                if isCleaning {
                    ProgressView().controlSize(.small)
                }
            }

            if scan.totalCount == 0 {
                Label(L("No AppleDouble (._*) or .DS_Store files found."), systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            } else {
                Pane(L("Matched files"), accessory: {
                    Badge(text: L("\(scan.totalCount)"), tint: .orange)
                }) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(scan.appleDoubleFiles + scan.dsStoreFiles) { item in
                                HStack {
                                    Badge(
                                        text: item.kind == .appleDouble ? "._*" : ".DS_Store",
                                        tint: item.kind == .appleDouble ? .blue : .orange
                                    )
                                    Text(item.relativePath)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func chooseFileOrFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Inspect")
        if panel.runModal() == .OK, let url = panel.url {
            inspectFile(url)
        }
    }

    private func inspectFile(_ url: URL, preservingMessage: String? = nil) {
        inspectTask?.cancel()
        let requestID = UUID()
        inspectRequestID = requestID
        inspectState = .loading(url)
        spotlightEntries = []
        spotlightError = nil
        spotlightQuery = ""
        metadataMessage = preservingMessage
        metadataError = nil
        pendingRemoval = nil
        isLoadingSpotlight = true

        inspectTask = Task {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }

            let result = await runOffMain { Result { try FileMetadataTool.inspect(at: url) } }
            guard inspectRequestID == requestID else { return }

            switch result {
            case .success(let loaded):
                inspectState = .loaded(loaded)
                do {
                    let spotlight = try await FileMetadataTool.readSpotlightMetadata(at: url)
                    guard inspectRequestID == requestID else { return }
                    spotlightEntries = spotlight
                } catch is CancellationError {
                } catch {
                    guard inspectRequestID == requestID else { return }
                    spotlightError = error.localizedDescription
                }
                if inspectRequestID == requestID {
                    isLoadingSpotlight = false
                }
            case .failure(let error):
                inspectState = .failed(url: url, message: error.localizedDescription)
                isLoadingSpotlight = false
            }
        }
    }

    private func toggleHidden(_ enabled: Bool, inspection: FileMetadataInspection) {
        metadataMessage = nil
        metadataError = nil
        do {
            _ = try FileMetadataTool.setHidden(enabled, matching: inspection)
            inspectFile(
                inspection.url,
                preservingMessage: enabled ? L("Marked hidden in Finder.") : L("Cleared hidden flag.")
            )
        } catch {
            metadataError = error.localizedDescription
        }
    }

    private func toggleImmutable(_ enabled: Bool, inspection: FileMetadataInspection) {
        metadataMessage = nil
        metadataError = nil
        do {
            _ = try FileMetadataTool.setImmutable(enabled, matching: inspection)
            inspectFile(
                inspection.url,
                preservingMessage: enabled ? L("Locked file.") : L("Unlocked file.")
            )
        } catch {
            metadataError = error.localizedDescription
        }
    }

    private func removeAttribute(_ target: PendingAttrRemoval) {
        metadataMessage = nil
        metadataError = nil
        do {
            try FileMetadataTool.removeAttribute(named: target.name, matching: target.inspection)
            inspectFile(target.inspection.url, preservingMessage: L("Removed \(target.name)."))
        } catch {
            metadataError = error.localizedDescription
        }
    }

    private func chooseCleanupFolder() {
        guard !isCleaning else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Scan")
        if panel.runModal() == .OK, let url = panel.url {
            scanCleanup(url)
        }
    }

    private func scanCleanup(
        _ url: URL,
        preservingMessage: String? = nil,
        preservingWarning: String? = nil,
        preservingError: String? = nil
    ) {
        cleanupTask?.cancel()
        let requestID = UUID()
        cleanupRequestID = requestID
        cleanupState = .scanning(url)
        cleanupMessage = preservingMessage
        cleanupWarning = preservingWarning
        cleanupError = preservingError

        cleanupTask = Task {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let result = await runOffMain { Result { try FileMetadataTool.scanCleanupFolder(at: url) } }
            guard cleanupRequestID == requestID else { return }
            switch result {
            case .success(let scan):
                cleanupState = .scanned(scan)
            case .failure(let error):
                cleanupState = .failed(url: url, message: error.localizedDescription)
            }
        }
    }

    private func cleanAppleDouble() {
        guard let scan = cleanupState.scan, !isCleaning else { return }
        let opID = UUID()
        cleanupOperationID = opID
        isCleaning = true
        cleanupMessage = nil
        cleanupWarning = nil
        cleanupError = nil

        Task {
            defer {
                if cleanupOperationID == opID { isCleaning = false }
            }
            let accessing = scan.rootURL.startAccessingSecurityScopedResource()
            defer { if accessing { scan.rootURL.stopAccessingSecurityScopedResource() } }

            let result = await runOffMain { Result { try FileMetadataTool.mergeAndCleanAppleDoubleFiles(from: scan) } }
            guard cleanupOperationID == opID else { return }

            switch result {
            case .success(let outcome):
                let warningText = formatCleanupWarning(
                    summary: outcome.skipped > 0
                        ? appleDoublePartialSummary(cleaned: outcome.cleaned, skipped: outcome.skipped)
                        : nil,
                    details: outcome.warnings
                )
                if let warningText {
                    scanCleanup(scan.rootURL, preservingWarning: warningText)
                } else {
                    scanCleanup(
                        scan.rootURL,
                        preservingMessage: appleDoubleCleanedSummary(cleaned: outcome.cleaned)
                    )
                }
            case .failure(let error):
                scanCleanup(scan.rootURL, preservingError: error.localizedDescription)
            }
        }
    }

    private func removeDSStores() {
        guard let scan = cleanupState.scan, !isCleaning else { return }
        let opID = UUID()
        cleanupOperationID = opID
        isCleaning = true
        cleanupMessage = nil
        cleanupWarning = nil
        cleanupError = nil

        Task {
            defer {
                if cleanupOperationID == opID { isCleaning = false }
            }
            let accessing = scan.rootURL.startAccessingSecurityScopedResource()
            defer { if accessing { scan.rootURL.stopAccessingSecurityScopedResource() } }

            let result = await runOffMain { Result { try FileMetadataTool.removeDSStoreFiles(from: scan) } }
            guard cleanupOperationID == opID else { return }

            switch result {
            case .success(let outcome):
                let warningText = formatCleanupWarning(
                    summary: outcome.skipped > 0
                        ? dsStorePartialSummary(cleaned: outcome.cleaned, skipped: outcome.skipped)
                        : nil,
                    details: outcome.warnings
                )
                if let warningText {
                    scanCleanup(scan.rootURL, preservingWarning: warningText)
                } else {
                    scanCleanup(
                        scan.rootURL,
                        preservingMessage: dsStoreDeletedSummary(cleaned: outcome.cleaned)
                    )
                }
            case .failure(let error):
                scanCleanup(scan.rootURL, preservingError: error.localizedDescription)
            }
        }
    }

    private func formatCleanupWarning(summary: String?, details: [String]) -> String? {
        let parts = ([summary].compactMap { $0 }) + details
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private func appleDoubleConfirmTitle(count: Int) -> String {
        count == 1
            ? L("Merge and remove 1 scanned AppleDouble (._*) file?")
            : L("Merge and remove \(count) scanned AppleDouble (._*) files?")
    }

    private func dsStoreConfirmTitle(count: Int) -> String {
        count == 1
            ? L("Delete 1 scanned .DS_Store file?")
            : L("Delete \(count) scanned .DS_Store files?")
    }

    private func appleDoubleCleanedSummary(cleaned: Int) -> String {
        cleaned == 1
            ? L("Merged and removed 1 AppleDouble file.")
            : L("Merged and removed \(cleaned) AppleDouble files.")
    }

    private func appleDoublePartialSummary(cleaned: Int, skipped: Int) -> String {
        let cleanedText = cleaned == 1
            ? L("Merged and removed 1 AppleDouble file")
            : L("Merged and removed \(cleaned) AppleDouble files")
        let skippedText = skipped == 1
            ? L("kept 1 unmergeable, conflicting, or changed file.")
            : L("kept \(skipped) unmergeable, conflicting, or changed files.")
        return "\(cleanedText); \(skippedText)"
    }

    private func dsStoreDeletedSummary(cleaned: Int) -> String {
        cleaned == 1
            ? L("Deleted 1 .DS_Store file.")
            : L("Deleted \(cleaned) .DS_Store files.")
    }

    private func dsStorePartialSummary(cleaned: Int, skipped: Int) -> String {
        let cleanedText = cleaned == 1
            ? L("Deleted 1 .DS_Store file")
            : L("Deleted \(cleaned) .DS_Store files")
        let skippedText = skipped == 1
            ? L("skipped 1 changed or protected file.")
            : L("skipped \(skipped) changed or protected files.")
        return "\(cleanedText); \(skippedText)"
    }
}
