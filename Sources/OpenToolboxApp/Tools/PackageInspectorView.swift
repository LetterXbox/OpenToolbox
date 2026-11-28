import AppKit
import OpenToolboxCore
import SwiftUI
import UniformTypeIdentifiers

struct PackageInspectorView: View {
    let tool: ToolDescriptor

    private enum Tab: String, CaseIterable, Identifiable {
        case packageFile
        case receipts

        var id: String { rawValue }
        var title: String {
            switch self {
            case .packageFile: L("Inspect .pkg")
            case .receipts: L("Installed Receipts")
            }
        }
    }

    private enum FileState {
        case idle
        case loading(URL)
        case loaded(PackageFileInspection)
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

    private enum ReceiptListState {
        case idle
        case loading
        case loaded([String])
        case failed(String)

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }

        var items: [String] {
            if case .loaded(let items) = self { return items }
            return []
        }
    }

    private enum ReceiptDetailState {
        case idle
        case loading(String)
        case loaded(InstalledReceiptDetails)
        case failed(id: String, message: String)

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }
    }

    @State private var tab: Tab = .packageFile
    @State private var fileState: FileState = .idle
    @State private var fileQuery = ""
    @State private var isTargeted = false
    @State private var fileTask: Task<Void, Never>?
    @State private var fileRequestID = UUID()

    @State private var receiptListState: ReceiptListState = .idle
    @State private var receiptQuery = ""
    @State private var selectedReceiptID: String?
    @State private var receiptDetailState: ReceiptDetailState = .idle
    @State private var receiptFileQuery = ""
    @State private var receiptListTask: Task<Void, Never>?
    @State private var receiptDetailTask: Task<Void, Never>?
    @State private var receiptListRequestID = UUID()
    @State private var receiptDetailRequestID = UUID()

    private var filteredReceipts: [String] {
        let needle = receiptQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return receiptListState.items }
        return receiptListState.items.filter { $0.lowercased().contains(needle) }
    }

    var body: some View {
        ToolPage(tool: tool) {
            HStack {
                Picker(L("Mode"), selection: $tab) {
                    ForEach(Tab.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 300)

                Spacer()

                if tab == .receipts {
                    Button(L("Refresh"), systemImage: "arrow.clockwise") { loadReceipts() }
                        .disabled(receiptListState.isLoading)
                }
            }

            if tab == .packageFile {
                packageFileContent
            } else {
                receiptsContent
            }
        }
        .onChange(of: tab) {
            if tab == .receipts, case .idle = receiptListState {
                loadReceipts()
            }
        }
        .onAppear {
            if tab == .receipts, case .idle = receiptListState {
                loadReceipts()
            }
        }
        .onDisappear {
            fileRequestID = UUID()
            receiptListRequestID = UUID()
            receiptDetailRequestID = UUID()
            fileTask?.cancel()
            receiptListTask?.cancel()
            receiptDetailTask?.cancel()
            if fileState.isLoading { fileState = .idle }
            if receiptListState.isLoading { receiptListState = .idle }
            if receiptDetailState.isLoading { receiptDetailState = .idle }
        }
        .reportsActivity(fileState.isLoading || receiptListState.isLoading || receiptDetailState.isLoading)
    }

    @ViewBuilder
    private var packageFileContent: some View {
        let targetURL = fileState.targetURL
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
                Image(systemName: "shippingbox").font(.title2).foregroundStyle(.secondary)
                Text(L("Drop a .pkg installer to preview its payload files")).foregroundStyle(.secondary)
            }
            Spacer()
            if fileState.isLoading {
                ProgressView().controlSize(.small)
            }
            Button(L("Choose .pkg…"), action: choosePackage)
                .disabled(fileState.isLoading)
        }
        .padding(12)
        .background(
            (isTargeted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06)),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard let first = urls.first, first.isFileURL else { return false }
            inspectPackage(first)
            return true
        } isTargeted: { isTargeted = $0 }

        switch fileState {
        case .idle:
            EmptyView()
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(_, let message):
            ErrorMessage(text: message)
        case .loaded(let inspection):
            let needle = fileQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let hasUnavailableBom = inspection.components.contains { $0.bomUnavailableReason != nil }
            HStack {
                TextField(L("Filter package files"), text: $fileQuery)
                    .textFieldStyle(.roundedBorder)
                CopyButton(
                    text: inspection.components.flatMap(\.files).joined(separator: "\n"),
                    label: L("Copy All Paths")
                )
            }
            if hasUnavailableBom {
                Label(
                    L("One or more package components have an unavailable file list."),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(inspection.components) { component in
                        let matchingFiles = needle.isEmpty
                            ? component.files
                            : component.files.filter { $0.lowercased().contains(needle) }

                        Pane(component.identifier, accessory: {
                            if let version = component.version {
                                Badge(text: version, tint: .secondary)
                            }
                            if component.bomUnavailableReason != nil {
                                Badge(text: L("File list unavailable"), tint: .orange)
                            } else {
                                Badge(
                                    text: matchingFiles.count == 1
                                        ? L("1 file")
                                        : L("\(matchingFiles.count) files"),
                                    tint: .blue
                                )
                            }
                        }) {
                            if let location = component.installLocation {
                                Text(L("Install location: \(location)"))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            if let unavailableReason = component.bomUnavailableReason {
                                Text(unavailableReason).foregroundStyle(.orange)
                            } else if matchingFiles.isEmpty {
                                Text(L("No matching payload files.")).foregroundStyle(.secondary)
                            } else {
                                CodeOutput(text: matchingFiles.prefix(2_000).joined(separator: "\n"))
                                    .frame(minHeight: 140, maxHeight: 280)
                                if matchingFiles.count > 2_000 {
                                    Text(L("Showing first 2,000 of \(matchingFiles.count) paths."))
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

    @ViewBuilder
    private var receiptsContent: some View {
        switch receiptListState {
        case .idle, .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ErrorMessage(text: message)
        case .loaded:
            HSplitView {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(L("Filter receipts"), text: $receiptQuery)
                        .textFieldStyle(.roundedBorder)
                    List(filteredReceipts, id: \.self, selection: $selectedReceiptID) { receipt in
                        Text(receipt)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(minWidth: 220, idealWidth: 280)
                .onChange(of: selectedReceiptID) {
                    if let selectedReceiptID {
                        inspectReceipt(selectedReceiptID)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    switch receiptDetailState {
                    case .idle:
                        ContentUnavailableView(
                            L("Select a receipt"),
                            systemImage: "shippingbox"
                        )
                    case .loading:
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .failed(_, let message):
                        ErrorMessage(text: message)
                    case .loaded(let detail):
                        let needle = receiptFileQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        let visibleFiles = needle.isEmpty
                            ? detail.files
                            : detail.files.filter { $0.lowercased().contains(needle) }

                        Pane(detail.packageID, accessory: {
                            CopyButton(text: detail.files.joined(separator: "\n"), label: L("Copy Paths"))
                        }) {
                            MacUtilityMetrics(rows: [
                                (L("Version"), detail.version),
                                (L("Install location"), detail.installLocation),
                                (L("Volume"), detail.volume),
                                (L("Installed"), detail.installDate?.formatted(date: .abbreviated, time: .shortened)),
                                (L("Files"), "\(detail.files.count)"),
                            ])
                        }

                        TextField(L("Filter installed files"), text: $receiptFileQuery)
                            .textFieldStyle(.roundedBorder)

                        CodeOutput(
                            text: visibleFiles.prefix(2_000).joined(separator: "\n"),
                            placeholder: L("No files recorded.")
                        )
                        if visibleFiles.count > 2_000 {
                            Text(L("Showing first 2,000 of \(visibleFiles.count) paths."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.leading, 12)
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func choosePackage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "pkg") ?? .item]
        panel.allowsMultipleSelection = false
        panel.prompt = L("Inspect")
        if panel.runModal() == .OK, let url = panel.url {
            inspectPackage(url)
        }
    }

    private func inspectPackage(_ url: URL) {
        fileTask?.cancel()
        let requestID = UUID()
        fileRequestID = requestID
        fileState = .loading(url)
        fileQuery = ""
        fileTask = Task {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let result = try await PackageInspector.inspectPackageFile(at: url)
                guard fileRequestID == requestID else { return }
                fileState = .loaded(result)
            } catch is CancellationError {
            } catch {
                guard fileRequestID == requestID else { return }
                fileState = .failed(url: url, message: error.localizedDescription)
            }
        }
    }

    private func loadReceipts() {
        receiptListTask?.cancel()
        let requestID = UUID()
        receiptListRequestID = requestID
        receiptListState = .loading
        receiptListTask = Task {
            do {
                let ids = try await PackageInspector.listInstalledReceipts()
                guard receiptListRequestID == requestID else { return }
                receiptListState = .loaded(ids)
            } catch is CancellationError {
            } catch {
                guard receiptListRequestID == requestID else { return }
                receiptListState = .failed(error.localizedDescription)
            }
        }
    }

    private func inspectReceipt(_ packageID: String) {
        receiptDetailTask?.cancel()
        let requestID = UUID()
        receiptDetailRequestID = requestID
        receiptDetailState = .loading(packageID)
        receiptFileQuery = ""
        receiptDetailTask = Task {
            do {
                let detail = try await PackageInspector.inspectInstalledReceipt(packageID)
                guard receiptDetailRequestID == requestID else { return }
                receiptDetailState = .loaded(detail)
            } catch is CancellationError {
            } catch {
                guard receiptDetailRequestID == requestID else { return }
                receiptDetailState = .failed(id: packageID, message: error.localizedDescription)
            }
        }
    }
}
