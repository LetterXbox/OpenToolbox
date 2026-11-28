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
                Label(message, systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .textSelection(.enabled)
            }
            if let error {
                ErrorMessage(text: error)
            }

            Pane(L("Background items"), accessory: {
                Badge(text: L("\(filteredEntries.count)"), tint: .secondary)
            }) {
                if isLoading && entries.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredEntries.isEmpty {
                    Text(entries.isEmpty ? L("No launch agents or daemons found.") : L("No items match your filter."))
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(filteredEntries) { entry in
                                agentRow(entry)
                            }
                        }
                    }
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

    private func agentRow(_ entry: LaunchAgentEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(entry.label).fontWeight(.medium).textSelection(.enabled)
                Badge(text: entry.domain.localizedTitle, tint: entry.domain == .userAgent ? .blue : .secondary)
                if entry.hasDuplicateLabel {
                    Badge(text: L("Duplicate Label"), tint: .orange)
                }
                if let pid = entry.runningPID {
                    Badge(text: L("PID \(String(pid))"), tint: .green)
                } else if entry.isEffectivelyDisabled {
                    Badge(text: L("Disabled"), tint: .orange)
                }
                if entry.runAtLoad {
                    Badge(text: L("Run at Login"), tint: .secondary)
                }
                if entry.keepAlive {
                    Badge(text: L("Keep Alive"), tint: .secondary)
                }
                if let interval = entry.startIntervalSeconds {
                    Badge(text: L("Every \(String(interval))s"), tint: .secondary)
                }
                Spacer()
                Button(L("Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([entry.plistURL])
                }
                if entry.domain.isManageableWithoutAdmin {
                    Button(entry.isEffectivelyDisabled ? L("Enable") : L("Disable")) {
                        pendingToggle = PendingToggle(entry: entry, enable: entry.isEffectivelyDisabled)
                    }
                    .disabled(isApplying || isLoading || !entry.canToggle)
                } else {
                    Badge(text: L("Read-only"), tint: .secondary)
                        .help(L("System launch agents and daemons are read-only in OpenToolbox."))
                }
            }
            if let command = entry.commandSummary {
                Text(command)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            Text(entry.plistURL.path)
                .font(.caption.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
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
