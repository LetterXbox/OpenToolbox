import AppKit
import OpenToolboxCore
import SwiftUI
import UniformTypeIdentifiers

struct AppInspectorView: View {
    let tool: ToolDescriptor

    @State private var report: AppInspectionReport?
    @State private var entitlementQuery = ""
    @State private var isLoading = false
    @State private var isTargeted = false
    @State private var error: String?
    @State private var inspectTask: Task<Void, Never>?

    private var filteredEntitlements: [EntitlementEntry] {
        guard let report else { return [] }
        let needle = entitlementQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return report.entitlements }
        return report.entitlements.filter {
            $0.key.lowercased().contains(needle) || $0.value.lowercased().contains(needle)
        }
    }

    var body: some View {
        ToolPage(tool: tool) {
            HStack(spacing: 12) {
                if let report {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: report.url.path))
                        .resizable()
                        .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(report.name).font(.headline)
                            Badge(text: report.targetKind.localizedTitle, tint: .secondary)
                            if let gatekeeper = report.gatekeeper {
                                Badge(
                                    text: gatekeeper.accepted ? L("Gatekeeper Accepted") : L("Gatekeeper Rejected"),
                                    tint: gatekeeper.accepted ? .green : .orange
                                )
                            }
                        }
                        Text(report.url.path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } else {
                    Image(systemName: "app.dashed").font(.largeTitle).foregroundStyle(.secondary)
                    Text(L("Drop an app, disk image, installer package, or binary"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.small)
                }
                Button(L("Choose…"), action: chooseItem)
                    .disabled(isLoading)
            }
            .padding(12)
            .background(
                (isTargeted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06)),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .dropDestination(for: URL.self) { urls, _ in
                guard let first = urls.first, first.isFileURL else { return false }
                inspect(first)
                return true
            } isTargeted: { isTargeted = $0 }

            if let error {
                ErrorMessage(text: error)
            }

            if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Pane(L("Overview"), accessory: {
                            Button(L("Show in Finder")) {
                                NSWorkspace.shared.activateFileViewerSelecting([report.url])
                            }
                        }) {
                            MacUtilityMetrics(rows: overviewRows(report))
                        }

                        if let signature = report.signature {
                            Pane(L("Code signature & Gatekeeper")) {
                                MacUtilityMetrics(rows: signatureRows(signature, gatekeeper: report.gatekeeper))
                                if !signature.authorities.isEmpty {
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
                                    .padding(.top, 4)
                                }
                            }
                        }

                        if !report.entitlements.isEmpty {
                            Pane(L("Entitlements"), accessory: {
                                Badge(text: L("\(report.entitlements.count)"), tint: .secondary)
                                if let xml = report.entitlementsXML {
                                    CopyButton(text: xml, label: L("Copy XML"))
                                }
                            }) {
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
                                        .padding(8)
                                        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .onDisappear { inspectTask?.cancel() }
        .reportsActivity(isLoading)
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

    private func signatureRows(
        _ signature: CodeSignatureInfo,
        gatekeeper: GatekeeperAssessment?
    ) -> [(String, String?)] {
        var rows: [(String, String?)] = [
            (L("Signature"), signature.kind.localizedTitle),
        ]
        if let verified = signature.isVerified {
            rows.append((L("Integrity"), verified ? L("Valid") : (signature.verificationDetail ?? L("Failed"))))
        }
        if let identifier = signature.identifier {
            rows.append((L("Signed identifier"), identifier))
        }
        if let team = signature.teamIdentifier {
            rows.append((L("Team ID"), team))
        }
        if signature.kind != .unsigned {
            rows.append((L("Hardened runtime"), signature.isHardenedRuntime ? L("Yes") : L("No")))
        }
        if let format = signature.format {
            rows.append((L("Format"), format))
        }
        if let timestamp = signature.timestamp {
            rows.append((L("Timestamp"), timestamp))
        }
        if let gatekeeper {
            rows.append((L("Gatekeeper"), gatekeeper.accepted ? L("Accepted") : L("Rejected")))
            if let source = gatekeeper.source {
                rows.append((L("Assessment source"), source))
            }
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
        isLoading = true
        error = nil
        entitlementQuery = ""
        inspectTask = Task {
            defer { isLoading = false }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                report = try await AppInspector.inspect(at: url)
            } catch is CancellationError {
            } catch {
                report = nil
                self.error = error.localizedDescription
            }
        }
    }
}
