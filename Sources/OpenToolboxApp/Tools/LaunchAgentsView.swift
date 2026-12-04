import AppKit
import OpenToolboxCore
import SwiftUI

struct LaunchAgentsView: View {
    let tool: ToolDescriptor

    private enum DomainFilter: String, CaseIterable, Identifiable {
        case all
        case userAgent
        case systemAgent
        case systemDaemon

        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: L("All")
            case .userAgent: L("User Agents")
            case .systemAgent: L("System Agents")
            case .systemDaemon: L("System Daemons")
            }
        }
    }

    private struct PendingToggle: Identifiable {
        let entry: LaunchAgentEntry
        let enable: Bool
        var id: String { entry.id }
    }

    @State private var domainFilter: DomainFilter = .all
    @State private var query = ""
    @State private var entries: [LaunchAgentEntry] = []
    @State private var isLoading = false
    @State private var isApplying = false
    @State private var message: String?
    @State private var warning: String?
    @State private var error: String?
    @State private var pendingToggle: PendingToggle?
    @State private var loadTask: Task<Void, Never>?
    @State private var loadRequestID = UUID()

    private var filteredEntries: [LaunchAgentEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return entries.filter { entry in
            let matchesDomain: Bool = switch domainFilter {
            case .all: true
            case .userAgent: entry.domain == .userAgent
            case .systemAgent: entry.domain == .systemAgent
            case .systemDaemon: entry.domain == .systemDaemon
            }
            guard matchesDomain else { return false }
            guard !needle.isEmpty else { return true }
            return entry.label.lowercased().contains(needle)
                || entry.plistURL.path.lowercased().contains(needle)
                || (entry.commandSummary?.lowercased().contains(needle) ?? false)
        }
    }

    var body: some View {
        ToolPage(tool: tool) {
            HStack {
                Picker(L("Domain"), selection: $domainFilter) {
                    ForEach(DomainFilter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .labelsHidden()
                .fixedSize()

                TextField(L("Filter by label or command"), text: $query)
                    .textFieldStyle(.roundedBorder)

                Button(L("Refresh"), systemImage: "arrow.clockwise") { refresh() }
                    .disabled(isLoading || isApplying)
            }

            if let message {
                StatusMessage(.success, text: message)
            }
            if let warning {
                StatusMessage(.warning, text: warning)
            }
            if let error {
                ErrorMessage(text: error)
            }

            Pane(L("Background items"), count: filteredEntries.count) {
                if isLoading && entries.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredEntries.isEmpty {
                    Text(entries.isEmpty ? L("No launch agents or daemons found.") : L("No items match your filter."))
                        .foregroundStyle(.secondary)
                } else {
                    Table(of: LaunchAgentEntry.self) {
                        TableColumn(L("Label")) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.label)
                                    .fontWeight(.medium)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(entry.plistURL.path)
                                if let command = entry.commandSummary {
                                    Text(command)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(command)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .width(min: 160, ideal: 220)

                        TableColumn(L("Domain")) { entry in
                            Text(entry.domain.localizedTitle)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .width(min: 86, ideal: 100, max: 118)

                        TableColumn(L("Status")) { entry in
                            HStack(spacing: 4) {
                                if let pid = entry.runningPID {
                                    Badge(text: L("PID \(String(pid))"), tint: .green)
                                } else if entry.isStatusVerified {
                                    if entry.isEffectivelyDisabled {
                                        Badge(text: L("Disabled"), tint: .orange)
                                    } else {
                                        Text(L("Enabled"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } else {
                                    Text(L("Unknown"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .help(
                                            entry.plistDisabled
                                                ? L("Disabled in plist; live launchctl status is unavailable.")
                                                : L("Live launchctl status is unavailable.")
                                        )
                                }
                                if entry.hasDuplicateLabel {
                                    Badge(text: L("Duplicate"), tint: .orange)
                                        .help(L("Duplicate Label"))
                                }
                            }
                        }
                        .width(min: 76, ideal: 94, max: 140)

                        TableColumn(L("Triggers")) { entry in
                            Text(triggerSummary(for: entry))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(triggerSummary(for: entry))
                        }
                        .width(min: 84, ideal: 115, max: 150)

                        TableColumn(L("Actions")) { entry in
                            HStack(spacing: 8) {
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([entry.plistURL])
                                } label: {
                                    Image(systemName: "folder")
                                }
                                .buttonStyle(.borderless)
                                .help(L("Show in Finder"))
                                .accessibilityLabel(L("Show in Finder"))

                                if entry.domain.isManageableWithoutAdmin {
                                    if entry.isStatusVerified {
                                        Button(entry.isEffectivelyDisabled ? L("Enable") : L("Disable")) {
                                            pendingToggle = PendingToggle(entry: entry, enable: entry.isEffectivelyDisabled)
                                        }
                                        .controlSize(.small)
                                        .fixedSize()
                                        .disabled(isApplying || isLoading || !entry.canToggle)
                                    } else {
                                        Button(L("Refresh"), action: refresh)
                                            .controlSize(.small)
                                            .fixedSize()
                                            .disabled(isApplying || isLoading)
                                            .help(L("Refresh to verify launchctl status before changing."))
                                    }
                                } else {
                                    Text(L("Read-only"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize()
                                        .help(L("System launch agents and daemons are read-only in OpenToolbox."))
                                }
                            }
                        }
                        .width(min: 108, ideal: 118, max: 132)
                    } rows: {
                        ForEach(filteredEntries) { entry in
                            TableRow(entry)
                                .contextMenu {
                                    Button(L("Copy Label")) {
                                        Clipboard.copy(entry.label)
                                    }
                                    if let command = entry.commandSummary {
                                        Button(L("Copy Command")) {
                                            Clipboard.copy(command)
                                        }
                                    }
                                    Divider()
                                    Button(L("Show in Finder")) {
                                        NSWorkspace.shared.activateFileViewerSelecting([entry.plistURL])
                                    }
                                    if entry.domain.isManageableWithoutAdmin {
                                        if entry.isStatusVerified {
                                            Button(entry.isEffectivelyDisabled ? L("Enable") : L("Disable")) {
                                                pendingToggle = PendingToggle(entry: entry, enable: entry.isEffectivelyDisabled)
                                            }
                                            .disabled(isApplying || isLoading || !entry.canToggle)
                                        } else {
                                            Button(L("Refresh"), action: refresh)
                                                .disabled(isApplying || isLoading)
                                        }
                                    }
                                }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: UITokens.cornerRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: UITokens.cornerRadius)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.65))
                    )
                }
            }
        }
        .onAppear {
            if entries.isEmpty { refresh() }
        }
        .onDisappear {
            loadRequestID = UUID()
            loadTask?.cancel()
            isLoading = false
        }
        .confirmationDialog(
            pendingToggle?.enable == true
                ? L("Enable \(pendingToggle?.entry.label ?? "")?")
                : L("Disable \(pendingToggle?.entry.label ?? "")?"),
            isPresented: Binding(
                get: { pendingToggle != nil },
                set: { if !$0 { pendingToggle = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingToggle
        ) { change in
            Button(
                change.enable ? L("Enable") : L("Disable"),
                role: change.enable ? nil : .destructive
            ) {
                applyToggle(change)
            }
            Button(L("Cancel"), role: .cancel) {}
        } message: { change in
            if let command = change.entry.commandSummary {
                Text(
                    change.enable
                        ? L("Enables and loads \(command).")
                        : L("Disables and unloads \(command).")
                )
            } else {
                Text(
                    change.enable
                        ? L("Enables and loads this user launch agent.")
                        : L("Disables and unloads this user launch agent.")
                )
            }
        }
        .reportsActivity(isLoading || isApplying)
    }

    private func triggerSummary(for entry: LaunchAgentEntry) -> String {
        var parts: [String] = []
        if entry.runAtLoad { parts.append(L("Run at Login")) }
        if entry.keepAlive { parts.append(L("Keep Alive")) }
        if let interval = entry.startIntervalSeconds {
            parts.append(L("Every \(String(interval))s"))
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private func refresh(
        preservingMessage: String? = nil,
        preservingWarning: String? = nil,
        preservingError: String? = nil
    ) {
        loadTask?.cancel()
        let requestID = UUID()
        loadRequestID = requestID
        isLoading = true
        message = preservingMessage
        warning = preservingWarning
        error = preservingError
        pendingToggle = nil
        loadTask = Task {
            defer {
                if loadRequestID == requestID {
                    isLoading = false
                }
            }
            let loaded = await LaunchAgents.listAll()
            guard loadRequestID == requestID else { return }
            entries = loaded
        }
    }

    private func applyToggle(_ change: PendingToggle) {
        guard !isApplying else { return }
        isApplying = true
        message = nil
        warning = nil
        error = nil
        Task {
            defer { isApplying = false }
            do {
                let outcome = try await LaunchAgents.setEnabled(change.enable, for: change.entry)
                switch outcome {
                case .completed(let text):
                    refresh(preservingMessage: text)
                case .partial(let text):
                    refresh(preservingWarning: text)
                }
            } catch {
                refresh(preservingError: error.localizedDescription)
            }
        }
    }
}
