import AppKit
import OpenToolboxCore
import SwiftUI
import UniformTypeIdentifiers

struct AppInspectorView: View {
    let tool: ToolDescriptor

    private enum InspectionState {
        case idle
        case loading(URL)
        case loaded(AppInspectionReport)
        case failed(url: URL, message: String)

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }

        var report: AppInspectionReport? {
            if case .loaded(let report) = self { return report }
            return nil
        }

        var targetURL: URL? {
            switch self {
            case .idle: nil
            case .loading(let url), .failed(let url, _): url
            case .loaded(let report): report.url
            }
        }
    }

    @State private var state: InspectionState = .idle
    @State private var gatekeeperResult: GatekeeperCheckResult?
    @State private var gatekeeperError: String?
    @State private var entitlementQuery = ""
    @State private var isCheckingGatekeeper = false
    @State private var isTargeted = false
    @State private var inspectTask: Task<Void, Never>?
    @State private var gatekeeperTask: Task<Void, Never>?
    @State private var inspectRequestID = UUID()
    @State private var gatekeeperRequestID = UUID()

    private var filteredEntitlements: [EntitlementEntry] {
        guard let report = state.report else { return [] }
        let needle = entitlementQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return report.entitlements }
        return report.entitlements.filter {
            $0.key.lowercased().contains(needle) || $0.value.lowercased().contains(needle)
        }
    }

    var body: some View {
        ToolPage(tool: tool) {
            DropZone(isEmpty: state.report == nil && state.targetURL == nil, isTargeted: isTargeted, minHeight: 88) {
                HStack(spacing: 12) {
                    if let report = state.report {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: report.url.path))
                            .resizable()
                            .frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(report.name).font(.headline)
                                Text(report.targetKind.localizedTitle)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                if let gatekeeper = gatekeeperResult?.assessment {
                                    switch gatekeeper.verdict {
                                    case .accepted:
                                        Badge(text: L("Gatekeeper Accepted"), tint: .green)
                                    case .rejected:
                                        Badge(text: L("Gatekeeper Rejected"), tint: .orange)
                                    case .error:
                                        Badge(text: L("Gatekeeper Unavailable"), tint: .red)
                                    }
                                }
                            }
                            Text(report.url.path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    } else if let targetURL = state.targetURL {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: targetURL.path))
                            .resizable()
                            .frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(targetURL.lastPathComponent).font(.headline)
                            Text(targetURL.path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    } else {
                        Image(systemName: "app.dashed").font(.title).foregroundStyle(.tertiary)
                        Text(L("Drop an app, disk image, installer package, or binary"))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if state.isLoading {
                        ProgressView().controlSize(.small)
                    }
                    Button(L("Choose…"), action: chooseItem)
                        .disabled(state.isLoading)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let first = urls.first, first.isFileURL else { return false }
                inspect(first)
                return true
            } isTargeted: { isTargeted = $0 }

            switch state {
            case .idle:
                EmptyView()
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(_, let message):
                ErrorMessage(text: message)
            case .loaded(let report):
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Pane(L("Overview"), accessory: {
                            Button(L("Show in Finder")) {
                                NSWorkspace.shared.activateFileViewerSelecting([report.url])
                            }
                        }) {
                            MetricsGrid(rows: overviewRows(report))
                                .surfaceCard()
                        }

                        if let signature = report.signature ?? gatekeeperResult?.packageSignature {
                            Pane(L("Code signature")) {
                                VStack(alignment: .leading, spacing: 10) {
                                    MetricsGrid(rows: signatureRows(signature))
                                    if !signature.authorities.isEmpty {
                                        Divider()
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(L("Certificate chain"))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            ForEach(signature.authorities.indices, id: \.self) { idx in
                                                Text("\(idx + 1). \(signature.authorities[idx])")
                                                    .font(.callout.monospaced())
                                                    .textSelection(.enabled)
                                            }
                                        }
                                    }
                                }
                                .surfaceCard()
                            }
                        }

                        Pane(L("Gatekeeper"), accessory: {
                            if isCheckingGatekeeper {
                                ProgressView().controlSize(.small)
                            }
                            Button(L("Check Gatekeeper")) {
                                checkGatekeeper(for: report)
                            }
                            .disabled(isCheckingGatekeeper || state.isLoading)
                        }) {
                            if let gatekeeperError {
                                ErrorMessage(text: gatekeeperError)
                            } else if let gatekeeper = gatekeeperResult?.assessment {
                                switch gatekeeper.verdict {
                                case .accepted, .rejected:
                                    MetricsGrid(rows: gatekeeperRows(gatekeeper))
                                        .surfaceCard()
                                case .error:
                                    ErrorMessage(
                                        text: gatekeeper.detail.isEmpty
                                            ? L("Gatekeeper could not assess this item.")
                                            : gatekeeper.detail
                                    )
                                }
                            } else {
                                Text(L("May contact Apple to check notarization."))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        switch report.entitlementsStatus {
                        case .notApplicable:
                            EmptyView()
                        case .unavailable(let detail):
                            Pane(L("Entitlements"), accessory: {
                                Badge(text: L("Unavailable"), tint: .orange)
                            }) {
                                ErrorMessage(text: detail ?? L("Could not inspect entitlements."))
                            }
                        case .loaded:
                            Pane(L("Entitlements"), count: report.entitlements.count, accessory: {
                                if let xml = report.entitlementsXML, !report.entitlements.isEmpty {
                                    CopyButton(text: xml, label: L("Copy XML"))
                                }
                            }) {
                                if report.entitlements.isEmpty {
                                    Text(L("No entitlements.")).foregroundStyle(.secondary)
                                } else {
                                    if report.entitlements.count > 6 {
                                        TextField(L("Filter entitlements"), text: $entitlementQuery)
                                            .textFieldStyle(.roundedBorder)
                                    }
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(filteredEntitlements) { item in
                                            HStack(alignment: .top, spacing: 12) {
                                                Text(item.key)
                                                    .font(.callout.monospaced())
                                                    .textSelection(.enabled)
                                                Spacer()
                                                Text(item.value)
                                                    .font(.callout.monospaced())
                                                    .foregroundStyle(.secondary)
                                                    .multilineTextAlignment(.trailing)
                                                    .textSelection(.enabled)
                                            }
                                            .surfaceCard(padding: 8)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .onDisappear {
            inspectRequestID = UUID()
            gatekeeperRequestID = UUID()
            inspectTask?.cancel()
            gatekeeperTask?.cancel()
            if state.isLoading { state = .idle }
            isCheckingGatekeeper = false
        }
        .reportsActivity(state.isLoading || isCheckingGatekeeper)
    }

    private func overviewRows(_ report: AppInspectionReport) -> [(String, String?)] {
        var rows: [(String, String?)] = [
            (L("Type"), report.targetKind.localizedTitle),
        ]
        if let bundleID = report.bundleIdentifier {
            rows.append((L("Bundle ID"), bundleID))
        }
        if let version = report.version {
            let formatted = report.buildNumber.map { "\(version) (\($0))" } ?? version
            rows.append((L("Version"), formatted))
        }
        if let minimumMacOS = report.minimumMacOS {
            rows.append((L("Minimum macOS"), minimumMacOS))
        }
        if let arch = report.architecture {
            rows.append((L("Architecture"), arch.summary))
        }
        return rows
    }

    private func signatureRows(_ signature: CodeSignatureInfo) -> [(String, String?)] {
        var rows: [(String, String?)] = [
            (L("Signature"), signature.kind.localizedTitle),
        ]
        if let verified = signature.isVerified {
            rows.append((L("Integrity"), verified ? L("Valid") : (signature.verificationDetail ?? L("Failed"))))
        } else if let detail = signature.verificationDetail {
            rows.append((L("Status"), detail))
        }
        if let identifier = signature.identifier {
            rows.append((L("Signed identifier"), identifier))
        }
        if let team = signature.teamIdentifier {
            rows.append((L("Team ID"), team))
        }
        if let hardened = signature.isHardenedRuntime {
            rows.append((L("Hardened runtime"), hardened ? L("Yes") : L("No")))
        }
        if let format = signature.format {
            rows.append((L("Format"), format))
        }
        if let timestamp = signature.timestamp {
            rows.append((L("Timestamp"), timestamp))
        }
        return rows
    }

    private func gatekeeperRows(_ assessment: GatekeeperAssessment) -> [(String, String?)] {
        var rows: [(String, String?)] = [
            (L("Assessment"), assessment.verdict == .accepted ? L("Accepted") : L("Rejected")),
        ]
        if let source = assessment.source {
            rows.append((L("Source"), source))
        }
        if let origin = assessment.origin {
            rows.append((L("Origin"), origin))
        }
        return rows
    }

    private func chooseItem() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L("Inspect")
        if panel.runModal() == .OK, let url = panel.url {
            inspect(url)
        }
    }

    private func inspect(_ url: URL) {
        inspectTask?.cancel()
        gatekeeperTask?.cancel()
        let requestID = UUID()
        inspectRequestID = requestID
        gatekeeperRequestID = UUID()
        state = .loading(url)
        isCheckingGatekeeper = false
        gatekeeperResult = nil
        gatekeeperError = nil
        entitlementQuery = ""
        inspectTask = Task {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let loaded = try await AppInspector.inspect(at: url)
                guard inspectRequestID == requestID else { return }
                state = .loaded(loaded)
            } catch is CancellationError {
            } catch {
                guard inspectRequestID == requestID else { return }
                state = .failed(url: url, message: error.localizedDescription)
            }
        }
    }

    private func checkGatekeeper(for targetReport: AppInspectionReport) {
        gatekeeperTask?.cancel()
        let requestID = UUID()
        gatekeeperRequestID = requestID
        isCheckingGatekeeper = true
        gatekeeperError = nil
        gatekeeperResult = nil
        gatekeeperTask = Task {
            defer {
                if gatekeeperRequestID == requestID {
                    isCheckingGatekeeper = false
                }
            }
            let accessing = targetReport.url.startAccessingSecurityScopedResource()
            defer { if accessing { targetReport.url.stopAccessingSecurityScopedResource() } }
            do {
                let result = try await AppInspector.assessGatekeeper(
                    at: targetReport.url,
                    kind: targetReport.targetKind
                )
                guard gatekeeperRequestID == requestID else { return }
                gatekeeperResult = result
            } catch is CancellationError {
            } catch {
                guard gatekeeperRequestID == requestID else { return }
                gatekeeperError = error.localizedDescription
            }
        }
    }
}
