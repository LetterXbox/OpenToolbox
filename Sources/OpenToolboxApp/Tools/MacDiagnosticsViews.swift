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
    @State private var activeRequestID = UUID()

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

            if isLoading && ((tab == .blockers && report == nil) || (tab == .history && events.isEmpty)) {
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
            error = nil
            if tab == .history && events.isEmpty { refresh() }
            if tab == .blockers && report == nil { refresh() }
        }
        .onDisappear {
            activeRequestID = UUID()
            loadTask?.cancel()
            isLoading = false
        }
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
                                        Text(L("PID \(entry.pid)"))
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
                                        Text(source.localizedTitle).font(.caption).foregroundStyle(.secondary)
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
        let requestID = UUID()
        activeRequestID = requestID
        isLoading = true
        error = nil
        let targetTab = tab
        loadTask = Task {
            defer {
                if activeRequestID == requestID {
                    isLoading = false
                }
            }
            do {
                switch targetTab {
                case .blockers:
                    let loaded = try await PowerDiagnostics.readAssertions()
                    guard activeRequestID == requestID else { return }
                    report = loaded
                case .history:
                    let loaded = try await PowerDiagnostics.readLog(limit: 100)
                    guard activeRequestID == requestID else { return }
                    events = loaded
                }
            } catch is CancellationError {
            } catch {
                guard activeRequestID == requestID else { return }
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

    private enum LocksState {
        case idle
        case loading(URL)
        case loaded(url: URL, report: FileLocksReport)
        case cancelled(URL)
        case failed(url: URL, message: String)

        var targetURL: URL? {
            switch self {
            case .idle: nil
            case .loading(let url), .loaded(let url, _), .cancelled(let url), .failed(let url, _): url
            }
        }
    }

    private struct PendingTermination: Identifiable {
        let identity: ProcessIdentity
        let command: String
        var id: Int32 { identity.pid }
    }

    @State private var tab: Tab = .ports
    @State private var protocolFilter: PortProtocolFilter = .tcp
    @State private var query = ""
    @State private var portsReport: ListeningPortsReport?
    @State private var portsError: String?
    @State private var locksState: LocksState = .idle
    @State private var mountedVolumes: [MountedVolume] = []
    @State private var isLoadingPorts = false
    @State private var isLoadingLocks = false
    @State private var isTargeted = false
    @State private var actionError: String?
    @State private var message: String?
    @State private var pendingTermination: PendingTermination?
    @State private var portsTask: Task<Void, Never>?
    @State private var locksTask: Task<Void, Never>?
    @State private var portsRequestID = UUID()
    @State private var locksRequestID = UUID()

    private var isLoading: Bool {
        tab == .ports ? isLoadingPorts : isLoadingLocks
    }

    private var filteredPorts: [NetworkPortEntry] {
        let entries = portsReport?.entries ?? []
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return entries }
        return entries.filter { entry in
            String(entry.port).contains(needle)
                || String(entry.pid).contains(needle)
                || entry.command.lowercased().contains(needle)
                || entry.address.lowercased().contains(needle)
                || entry.ipVersion.lowercased().contains(needle)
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
                    Button(L("Cancel")) { cancelCurrentScan() }
                    ProgressView().controlSize(.small)
                }
            }

            if let message {
                Label(message, systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            if let actionError {
                ErrorMessage(text: actionError)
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
            if portsReport == nil { loadPorts() }
        }
        .onChange(of: protocolFilter) { loadPorts() }
        .onChange(of: tab) {
            message = nil
            actionError = nil
            pendingTermination = nil
            if tab == .locks {
                mountedVolumes = MountedVolume.ejectCandidates(from: MountedVolume.mounted())
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        }
        .onDisappear {
            portsRequestID = UUID()
            locksRequestID = UUID()
            portsTask?.cancel()
            locksTask?.cancel()
            isLoadingPorts = false
            isLoadingLocks = false
        }
        .confirmationDialog(
            L("Quit \(pendingTermination?.command ?? "") (PID \(pendingTermination?.identity.pid ?? 0))?"),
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
        .reportsActivity(isLoadingPorts || isLoadingLocks)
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
                .disabled(isLoadingPorts)
        }

        if let portsError {
            ErrorMessage(text: portsError)
        }

        if let warning = portsReport?.warning {
            Label(warning, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.callout)
                .textSelection(.enabled)
        }

        Pane(L("Ports"), accessory: {
            Badge(text: L("\(filteredPorts.count)"), tint: .secondary)
        }) {
            if filteredPorts.isEmpty {
                Text(
                    (portsReport?.entries.isEmpty ?? true)
                        ? L("No listening ports visible to your user account.")
                        : L("No ports match your filter.")
                )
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
                                if !entry.ipVersion.isEmpty {
                                    Badge(text: entry.ipVersion, tint: .secondary)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(entry.command).fontWeight(.medium)
                                        Text(L("PID \(entry.pid)"))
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
                                if let identity = entry.processIdentity {
                                    Button(L("Quit")) {
                                        pendingTermination = PendingTermination(
                                            identity: identity,
                                            command: entry.command
                                        )
                                    }
                                    .disabled(isLoadingPorts)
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
        let targetURL = locksState.targetURL
        HStack(spacing: 12) {
            if let targetURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: targetURL.path))
                    .resizable()
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(targetURL.lastPathComponent).fontWeight(.medium)
                    Text(targetURL.path)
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
                .disabled(isLoadingLocks)
            if let targetURL {
                Button(L("Refresh"), systemImage: "arrow.clockwise") { loadLocks(at: targetURL) }
                    .disabled(isLoadingLocks)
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
                        .disabled(isLoadingLocks)
                    }
                }
            }
        }

        switch locksState {
        case .idle:
            EmptyView()
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .cancelled:
            Text(L("Scan cancelled.")).foregroundStyle(.secondary)
        case .failed(_, let failure):
            ErrorMessage(text: failure)
        case .loaded(_, let report):
            if let warning = report.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .textSelection(.enabled)
            }
            Pane(L("Open file handles"), accessory: {
                Badge(
                    text: L("\(report.entries.count)"),
                    tint: report.warning != nil ? .orange : (report.entries.isEmpty ? .green : .orange)
                )
            }) {
                if report.entries.isEmpty {
                    if report.warning != nil {
                        Text(L("No matching handles were reported, but the scan was incomplete."))
                            .foregroundStyle(.secondary)
                    } else {
                        Label(
                            L("No processes visible to your user account are holding this open."),
                            systemImage: "checkmark.circle"
                        )
                        .foregroundStyle(.green)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(report.entries) { entry in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(entry.command).fontWeight(.medium)
                                            Text(L("PID \(entry.pid)"))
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
                                    if let identity = entry.processIdentity {
                                        Button(L("Quit")) {
                                            pendingTermination = PendingTermination(
                                                identity: identity,
                                                command: entry.command
                                            )
                                        }
                                        .disabled(isLoadingLocks)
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

    private func cancelCurrentScan() {
        if tab == .ports {
            portsRequestID = UUID()
            portsTask?.cancel()
            isLoadingPorts = false
        } else {
            locksRequestID = UUID()
            locksTask?.cancel()
            isLoadingLocks = false
            if case .loading(let url) = locksState {
                locksState = .cancelled(url)
            }
        }
    }

    private func loadPorts() {
        portsTask?.cancel()
        let requestID = UUID()
        portsRequestID = requestID
        isLoadingPorts = true
        portsError = nil
        actionError = nil
        message = nil
        pendingTermination = nil
        let filter = protocolFilter
        portsTask = Task {
            defer {
                if portsRequestID == requestID {
                    isLoadingPorts = false
                }
            }
            do {
                let loaded = try await PortsAndLocks.listListeningPorts(filter: filter)
                guard portsRequestID == requestID else { return }
                portsReport = loaded
            } catch is CancellationError {
            } catch {
                guard portsRequestID == requestID else { return }
                portsError = error.localizedDescription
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
        locksTask?.cancel()
        let requestID = UUID()
        locksRequestID = requestID
        locksState = .loading(url)
        isLoadingLocks = true
        actionError = nil
        message = nil
        pendingTermination = nil
        locksTask = Task {
            defer {
                if locksRequestID == requestID {
                    isLoadingLocks = false
                }
            }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let report = try await PortsAndLocks.listLocks(at: url)
                guard locksRequestID == requestID else { return }
                locksState = .loaded(url: url, report: report)
            } catch is CancellationError {
                if locksRequestID == requestID {
                    locksState = .cancelled(url)
                }
            } catch {
                guard locksRequestID == requestID else { return }
                locksState = .failed(url: url, message: error.localizedDescription)
            }
        }
    }

    private func terminate(_ target: PendingTermination) {
        actionError = nil
        message = nil
        do {
            try PortsAndLocks.terminateProcess(target.identity)
            message = L("Sent quit signal to \(target.command) (PID \(target.identity.pid)).")
            if tab == .ports {
                portsTask?.cancel()
                let requestID = UUID()
                portsRequestID = requestID
                portsTask = Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard portsRequestID == requestID, !Task.isCancelled else { return }
                    loadPorts()
                }
            } else if let targetURL = locksState.targetURL {
                locksTask?.cancel()
                let requestID = UUID()
                locksRequestID = requestID
                locksTask = Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard locksRequestID == requestID, !Task.isCancelled else { return }
                    loadLocks(at: targetURL)
                }
            }
        } catch {
            actionError = error.localizedDescription
        }
    }
}
