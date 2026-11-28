import AppKit
import OpenToolboxCore
import SwiftUI
import UniformTypeIdentifiers

struct SleepWakeDiagnosticsView: View {
    let tool: ToolDescriptor

    private enum Tab: String, CaseIterable, Identifiable {
        case blockers
        case history

        var id: String { rawValue }
        var title: String {
            switch self {
            case .blockers: L("Sleep Blockers")
            case .history: L("Wake History")
            }
        }
    }

    private enum EventFilter: String, CaseIterable, Identifiable {
        case all
        case wake
        case darkWake
        case sleep

        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: L("All")
            case .wake: L("Wake")
            case .darkWake: L("Dark Wake")
            case .sleep: L("Sleep")
            }
        }
    }

    @State private var tab: Tab = .blockers
    @State private var sleepBlockersOnly = true
    @State private var eventFilter: EventFilter = .all
    @State private var report: PowerAssertionsReport?
    @State private var events: [PowerLogEvent] = []
    @State private var isLoading = false
    @State private var error: String?
    @State private var loadTask: Task<Void, Never>?

    private var displayedAssertions: [PowerAssertionEntry] {
        guard let report else { return [] }
        return sleepBlockersOnly ? report.sleepBlockers : report.assertions
    }

    private var displayedEvents: [PowerLogEvent] {
        switch eventFilter {
        case .all: events
        case .wake: events.filter { $0.kind == .wake }
        case .darkWake: events.filter { $0.kind == .darkWake }
        case .sleep: events.filter { $0.kind == .sleep }
        }
    }

    var body: some View {
        ToolPage(tool: tool) {
            HStack {
                Picker(L("View"), selection: $tab) {
                    ForEach(Tab.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 280)

                Spacer()

                if tab == .blockers {
                    Toggle(L("Sleep blockers only"), isOn: $sleepBlockersOnly)
                } else {
                    Picker(L("Filter"), selection: $eventFilter) {
                        ForEach(EventFilter.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }

                Button(L("Refresh"), systemImage: "arrow.clockwise") { refresh() }
                    .disabled(isLoading)
            }

            if let error {
                ErrorMessage(text: error)
            }

            if isLoading && report == nil && events.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if tab == .blockers {
                blockersContent
            } else {
                historyContent
            }
        }
        .onAppear {
            if report == nil && events.isEmpty { refresh() }
        }
        .onChange(of: tab) {
            if tab == .history && events.isEmpty { refresh() }
            if tab == .blockers && report == nil { refresh() }
        }
        .onDisappear { loadTask?.cancel() }
        .reportsActivity(isLoading)
    }

    @ViewBuilder
    private var blockersContent: some View {
        if let report {
            let activeFlags = report.systemFlags
                .filter(\.value)
                .map(\.key)
                .sorted()

            if !activeFlags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(activeFlags, id: \.self) { flag in
                            Badge(text: flag, tint: flag.contains("Prevent") ? .orange : .secondary)
                        }
                    }
                }
            }

            Pane(L("Process assertions"), accessory: {
                Badge(
                    text: L("\(displayedAssertions.count)"),
                    tint: displayedAssertions.contains(where: \.blocksSleep) ? .orange : .secondary
                )
            }) {
                if displayedAssertions.isEmpty {
                    Text(
                        sleepBlockersOnly
                            ? L("Nothing is currently preventing sleep.")
                            : L("No active power assertions.")
                    )
                    .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(displayedAssertions) { entry in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(entry.processName).fontWeight(.medium)
                                        Text("PID \(entry.pid)")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Badge(
                                            text: entry.assertionType,
                                            tint: entry.blocksSleep ? .orange : .secondary
                                        )
                                        Text(entry.duration)
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    if let name = entry.name {
                                        Text(name)
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                    }
                                    if let details = entry.details {
                                        Text(details)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                    }
                                }
                                .padding(10)
                                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
            }

            if !report.kernelAssertions.isEmpty {
                Pane(L("Kernel assertions")) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(report.kernelAssertions) { item in
                                HStack {
                                    Text(item.description)
                                        .font(.callout.monospaced())
                                        .textSelection(.enabled)
                                    Spacer()
                                    if let owner = item.owner {
                                        Text(owner).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 110)
                }
            }
        }
    }

    @ViewBuilder
    private var historyContent: some View {
        Pane(L("Recent events"), accessory: {
            Badge(text: L("\(displayedEvents.count)"), tint: .secondary)
        }) {
            if displayedEvents.isEmpty {
                Text(L("No sleep or wake events found.")).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(displayedEvents) { event in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Badge(text: event.kind.localizedTitle, tint: tint(for: event.kind))
                                    if let date = event.date {
                                        Text(date.formatted(date: .abbreviated, time: .standard))
                                            .font(.callout.monospacedDigit())
                                    } else {
                                        Text(event.timestamp).font(.callout.monospacedDigit())
                                    }
                                    Spacer()
                                    if let source = event.powerSource {
                                        Text(source).font(.caption).foregroundStyle(.secondary)
                                    }
                                    if let charge = event.chargePercent {
                                        Text("\(charge)%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                    if let seconds = event.durationSeconds {
                                        Text(formatDuration(seconds))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(event.reason ?? event.summary)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            .padding(10)
                            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }

    private func tint(for kind: PowerEventKind) -> Color {
        switch kind {
        case .wake: .green
        case .darkWake: .orange
        case .sleep: .blue
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: TimeInterval(seconds)) ?? "\(seconds)s"
    }

    private func refresh() {
        loadTask?.cancel()
        isLoading = true
        error = nil
        let targetTab = tab
        loadTask = Task {
            defer { isLoading = false }
            do {
                switch targetTab {
                case .blockers:
                    report = try await PowerDiagnostics.readAssertions()
                case .history:
                    events = try await PowerDiagnostics.readLog(limit: 100)
                }
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct PortsAndLocksView: View {
    let tool: ToolDescriptor

    private enum Tab: String, CaseIterable, Identifiable {
        case ports
        case locks

        var id: String { rawValue }
        var title: String {
            switch self {
            case .ports: L("Open Ports")
            case .locks: L("File & Volume Locks")
            }
        }
    }

    private struct PendingTermination: Identifiable {
        let pid: Int32
        let command: String
        let startTime: ProcessStartTime?
        var id: Int32 { pid }
    }

    @State private var tab: Tab = .ports
    @State private var protocolFilter: PortProtocolFilter = .tcp
    @State private var query = ""
    @State private var ports: [NetworkPortEntry] = []
    @State private var locks: [FileLockEntry] = []
    @State private var mountedVolumes: [MountedVolume] = []
    @State private var inspectedURL: URL?
    @State private var isLoading = false
    @State private var isTargeted = false
    @State private var error: String?
    @State private var message: String?
    @State private var pendingTermination: PendingTermination?
    @State private var loadTask: Task<Void, Never>?

    private var filteredPorts: [NetworkPortEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return ports }
        return ports.filter { entry in
            String(entry.port).contains(needle)
                || String(entry.pid).contains(needle)
                || entry.command.lowercased().contains(needle)
                || entry.address.lowercased().contains(needle)
                || entry.user.lowercased().contains(needle)
        }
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

                if isLoading {
                    Button(L("Cancel")) { loadTask?.cancel() }
                    ProgressView().controlSize(.small)
                }
            }

            if let message {
                Label(message, systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            if let error {
                ErrorMessage(text: error)
            }

            if tab == .ports {
                portsContent
            } else {
                locksContent
            }
        }
        .onAppear {
            mountedVolumes = MountedVolume.ejectCandidates(from: MountedVolume.mounted())
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if ports.isEmpty { loadPorts() }
        }
        .onChange(of: protocolFilter) { loadPorts() }
        .onChange(of: tab) {
            message = nil
            error = nil
            if tab == .locks {
                mountedVolumes = MountedVolume.ejectCandidates(from: MountedVolume.mounted())
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        }
        .onDisappear { loadTask?.cancel() }
        .confirmationDialog(
            L("Quit \(pendingTermination?.command ?? "") (PID \(pendingTermination?.pid ?? 0))?"),
            isPresented: Binding(
                get: { pendingTermination != nil },
                set: { if !$0 { pendingTermination = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingTermination
        ) { target in
            Button(L("Quit Process"), role: .destructive) { terminate(target) }
            Button(L("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L("Unsaved work in this process may be lost."))
        }
        .reportsActivity(isLoading)
    }

    @ViewBuilder
    private var portsContent: some View {
        HStack {
            Picker(L("Protocol"), selection: $protocolFilter) {
                ForEach(PortProtocolFilter.allCases) { item in
                    Text(item.localizedTitle).tag(item)
                }
            }
            .labelsHidden()
            .fixedSize()

            TextField(L("Filter by port, process, or PID"), text: $query)
                .textFieldStyle(.roundedBorder)

            Button(L("Refresh"), systemImage: "arrow.clockwise") { loadPorts() }
                .disabled(isLoading)
        }

        Pane(L("Ports"), accessory: {
            Badge(text: L("\(filteredPorts.count)"), tint: .secondary)
        }) {
            if filteredPorts.isEmpty {
                Text(ports.isEmpty ? L("No matching ports found.") : L("No ports match your filter."))
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(filteredPorts) { entry in
                            HStack(spacing: 10) {
                                Text(":\(entry.port)")
                                    .font(.headline.monospacedDigit())
                                    .frame(minWidth: 68, alignment: .leading)
                                Badge(text: entry.networkProtocol, tint: entry.networkProtocol == "TCP" ? .blue : .purple)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(entry.command).fontWeight(.medium)
                                        Text("PID \(entry.pid)")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Text("\(entry.address):\(entry.port) · \(entry.user)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                Spacer()
                                InlineCopyButton(text: "\(entry.address):\(entry.port)")
                                if entry.canTerminate {
                                    Button(L("Quit")) {
                                        pendingTermination = PendingTermination(
                                            pid: entry.pid,
                                            command: entry.command,
                                            startTime: entry.startTime
                                        )
                                    }
                                    .disabled(isLoading)
                                }
                            }
                            .padding(10)
                            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var locksContent: some View {
        HStack(spacing: 12) {
            if let inspectedURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: inspectedURL.path))
                    .resizable()
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(inspectedURL.lastPathComponent).fontWeight(.medium)
                    Text(inspectedURL.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                Image(systemName: "doc.badge.gearshape").font(.title2).foregroundStyle(.secondary)
                Text(L("Drop a file, folder, or external volume")).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("Choose…"), action: chooseLockTarget)
                .disabled(isLoading)
            if let inspectedURL {
                Button(L("Refresh"), systemImage: "arrow.clockwise") { loadLocks(at: inspectedURL) }
                    .disabled(isLoading)
            }
        }
        .padding(12)
        .background(
            (isTargeted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06)),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard let first = urls.first, first.isFileURL else { return false }
            loadLocks(at: first)
            return true
        } isTargeted: { isTargeted = $0 }

        if !mountedVolumes.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(mountedVolumes) { volume in
                        Button {
                            loadLocks(at: volume.url)
                        } label: {
                            Label(volume.name, systemImage: "externaldrive")
                        }
                        .disabled(isLoading)
                    }
                }
            }
        }

        if inspectedURL != nil {
            Pane(L("Open file handles"), accessory: {
                Badge(text: L("\(locks.count)"), tint: locks.isEmpty ? .green : .orange)
            }) {
                if locks.isEmpty && !isLoading {
                    Label(L("No processes are currently holding this open."), systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(locks) { entry in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(entry.command).fontWeight(.medium)
                                            Text("PID \(entry.pid)")
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                            Badge(text: entry.fd, tint: .secondary)
                                        }
                                        Text(entry.path)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                    }
                                    Spacer()
                                    if entry.canTerminate {
                                        Button(L("Quit")) {
                                            pendingTermination = PendingTermination(
                                                pid: entry.pid,
                                                command: entry.command,
                                                startTime: entry.startTime
                                            )
                                        }
                                        .disabled(isLoading)
                                    }
                                }
                                .padding(10)
                                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
            }
        }
    }

    private func loadPorts() {
        loadTask?.cancel()
        isLoading = true
        error = nil
        message = nil
        let filter = protocolFilter
        loadTask = Task {
            defer { isLoading = false }
            do {
                ports = try await PortsAndLocks.listListeningPorts(filter: filter)
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func chooseLockTarget() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Inspect")
        if panel.runModal() == .OK, let url = panel.url {
            loadLocks(at: url)
        }
    }

    private func loadLocks(at url: URL) {
        loadTask?.cancel()
        inspectedURL = url
        isLoading = true
        error = nil
        message = nil
        loadTask = Task {
            defer { isLoading = false }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                locks = try await PortsAndLocks.listLocks(at: url)
            } catch is CancellationError {
            } catch {
                locks = []
                self.error = error.localizedDescription
            }
        }
    }

    private func terminate(_ target: PendingTermination) {
        error = nil
        message = nil
        do {
            try PortsAndLocks.terminateProcess(pid: target.pid, expectedStart: target.startTime)
            message = L("Sent quit signal to \(target.command) (PID \(target.pid)).")
            loadTask?.cancel()
            loadTask = Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                if tab == .ports {
                    loadPorts()
                } else if let inspectedURL {
                    loadLocks(at: inspectedURL)
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
