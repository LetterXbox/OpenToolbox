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

    private enum LoadState<Value> {
        case idle
        case loading
        case loaded(Value)
        case failed(String)

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }

        var value: Value? {
            if case .loaded(let value) = self { return value }
            return nil
        }

        var error: String? {
            if case .failed(let message) = self { return message }
            return nil
        }
    }

    @State private var tab: Tab = .blockers
    @State private var sleepBlockersOnly = true
    @State private var eventFilter: EventFilter = .all
    @State private var blockersState: LoadState<PowerAssertionsReport> = .idle
    @State private var historyState: LoadState<[PowerLogEvent]> = .idle
    @State private var blockersTask: Task<Void, Never>?
    @State private var historyTask: Task<Void, Never>?
    @State private var blockersRequestID = UUID()
    @State private var historyRequestID = UUID()

    private var isCurrentTabLoading: Bool {
        tab == .blockers ? blockersState.isLoading : historyState.isLoading
    }

    private var displayedAssertions: [PowerAssertionEntry] {
        guard let report = blockersState.value else { return [] }
        return sleepBlockersOnly ? report.sleepBlockers : report.assertions
    }

    private var displayedEvents: [PowerLogEvent] {
        guard let events = historyState.value else { return [] }
        switch eventFilter {
        case .all: return events
        case .wake: return events.filter { $0.kind == .wake }
        case .darkWake: return events.filter { $0.kind == .darkWake }
        case .sleep: return events.filter { $0.kind == .sleep }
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

                Button(L("Refresh"), systemImage: "arrow.clockwise") { refreshCurrentTab() }
                    .disabled(isCurrentTabLoading)
            }

            if tab == .blockers {
                blockersContent
            } else {
                historyContent
            }
        }
        .onAppear {
            if tab == .blockers, case .idle = blockersState { refreshBlockers() }
            if tab == .history, case .idle = historyState { refreshHistory() }
        }
        .onChange(of: tab) {
            if tab == .history, case .idle = historyState { refreshHistory() }
            if tab == .blockers, case .idle = blockersState { refreshBlockers() }
        }
        .onDisappear {
            blockersRequestID = UUID()
            historyRequestID = UUID()
            blockersTask?.cancel()
            historyTask?.cancel()
            if blockersState.isLoading { blockersState = .idle }
            if historyState.isLoading { historyState = .idle }
        }
        .reportsActivity(blockersState.isLoading || historyState.isLoading)
    }

    @ViewBuilder
    private var blockersContent: some View {
        switch blockersState {
        case .idle, .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ErrorMessage(text: message)
        case .loaded(let report):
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

            Pane(L("Process assertions"), count: displayedAssertions.count) {
                if displayedAssertions.isEmpty {
                    Text(
                        sleepBlockersOnly
                            ? L("Nothing is currently preventing sleep.")
                            : L("No active power assertions.")
                    )
                    .foregroundStyle(.secondary)
                } else {
                    Table(of: PowerAssertionEntry.self) {
                        TableColumn(L("Process")) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.processName)
                                    .fontWeight(.medium)
                                    .lineLimit(1)
                                Text(L("PID \(String(entry.pid))"))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                        .width(min: 120, ideal: 160)

                        TableColumn(L("Type")) { entry in
                            Badge(
                                text: entry.assertionType,
                                tint: entry.blocksSleep ? .orange : .secondary
                            )
                        }
                        .width(min: 130, ideal: 180)

                        TableColumn(L("Duration")) { entry in
                            Text(entry.duration)
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .width(min: 70, ideal: 90, max: 110)

                        TableColumn(L("Reason")) { entry in
                            let summary = assertionSummary(entry)
                            Text(summary.isEmpty ? "—" : summary)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .help(summary)
                        }
                    } rows: {
                        ForEach(displayedAssertions) { entry in
                            TableRow(entry)
                                .contextMenu {
                                    let summary = assertionSummary(entry)
                                    if !summary.isEmpty {
                                        Button(L("Copy Reason")) { Clipboard.copy(summary) }
                                    }
                                    Button(L("Copy Row")) {
                                        let parts = [
                                            "\(entry.processName) (PID \(entry.pid))",
                                            entry.assertionType,
                                            entry.duration,
                                            summary.isEmpty ? nil : summary,
                                        ].compactMap { $0 }
                                        Clipboard.copy(parts.joined(separator: " — "))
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
        switch historyState {
        case .idle, .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ErrorMessage(text: message)
        case .loaded(let allEvents):
            Pane(L("Recent events"), count: displayedEvents.count) {
                if displayedEvents.isEmpty {
                    Text(
                        allEvents.isEmpty
                            ? L("No sleep or wake events found in recent power logs.")
                            : L("No events match this filter.")
                    )
                    .foregroundStyle(.secondary)
                } else {
                    Table(of: PowerLogEvent.self) {
                        TableColumn(L("Event")) { event in
                            Badge(text: event.kind.localizedTitle, tint: tint(for: event.kind))
                        }
                        .width(min: 76, ideal: 92, max: 110)

                        TableColumn(L("Time")) { event in
                            if let date = event.date {
                                Text(date.formatted(date: .abbreviated, time: .standard))
                                    .font(.callout.monospacedDigit())
                            } else {
                                Text(event.timestamp).font(.callout.monospacedDigit())
                            }
                        }
                        .width(min: 145, ideal: 170)

                        TableColumn(L("Power")) { event in
                            let parts = [
                                event.powerSource?.localizedTitle,
                                event.chargePercent.map { (Double($0) / 100).formatted(.percent) },
                            ].compactMap { $0 }
                            Text(parts.isEmpty ? "—" : parts.joined(separator: " · "))
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .width(min: 80, ideal: 105, max: 130)

                        TableColumn(L("Duration")) { event in
                            Text(event.durationSeconds.map(formatDuration) ?? "—")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .width(min: 60, ideal: 75, max: 95)

                        TableColumn(L("Reason")) { event in
                            let detail = event.reason ?? event.summary
                            Text(detail)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .help(detail)
                        }
                    } rows: {
                        ForEach(displayedEvents) { event in
                            TableRow(event)
                                .contextMenu {
                                    let detail = event.reason ?? event.summary
                                    Button(L("Copy Reason")) { Clipboard.copy(detail) }
                                    Button(L("Copy Event")) {
                                        let time = event.date?.formatted(date: .abbreviated, time: .standard) ?? event.timestamp
                                        Clipboard.copy("\(event.kind.localizedTitle) · \(time) — \(detail)")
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
    }

    private func assertionSummary(_ entry: PowerAssertionEntry) -> String {
        [entry.name, entry.details].compactMap { $0 }.joined(separator: " — ")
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

    private func refreshCurrentTab() {
        switch tab {
        case .blockers: refreshBlockers()
        case .history: refreshHistory()
        }
    }

    private func refreshBlockers() {
        blockersTask?.cancel()
        let requestID = UUID()
        blockersRequestID = requestID
        blockersState = .loading
        blockersTask = Task {
            do {
                let loaded = try await PowerDiagnostics.readAssertions()
                guard blockersRequestID == requestID else { return }
                blockersState = .loaded(loaded)
            } catch is CancellationError {
            } catch {
                guard blockersRequestID == requestID else { return }
                blockersState = .failed(error.localizedDescription)
            }
        }
    }

    private func refreshHistory() {
        historyTask?.cancel()
        let requestID = UUID()
        historyRequestID = requestID
        historyState = .loading
        historyTask = Task {
            do {
                let loaded = try await PowerDiagnostics.readLog(limit: 100)
                guard historyRequestID == requestID else { return }
                historyState = .loaded(loaded)
            } catch is CancellationError {
            } catch {
                guard historyRequestID == requestID else { return }
                historyState = .failed(error.localizedDescription)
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

    private enum PortsState {
        case idle
        case loading(PortProtocolFilter)
        case loaded(filter: PortProtocolFilter, report: ListeningPortsReport)
        case cancelled(PortProtocolFilter)
        case failed(filter: PortProtocolFilter, message: String)

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }
    }

    private enum LocksState {
        case idle
        case loading(URL)
        case loaded(url: URL, report: FileLocksReport)
        case cancelled(URL)
        case failed(url: URL, message: String)

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }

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
    @State private var portsState: PortsState = .idle
    @State private var locksState: LocksState = .idle
    @State private var mountedVolumes: [MountedVolume] = []
    @State private var isTargeted = false
    @State private var actionError: String?
    @State private var message: String?
    @State private var pendingTermination: PendingTermination?
    @State private var portsTask: Task<Void, Never>?
    @State private var locksTask: Task<Void, Never>?
    @State private var portsRequestID = UUID()
    @State private var locksRequestID = UUID()

    private var isLoading: Bool {
        tab == .ports ? portsState.isLoading : locksState.isLoading
    }

    private func filteredPorts(from entries: [NetworkPortEntry]) -> [NetworkPortEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return entries }
        return entries.filter { entry in
            String(entry.port).contains(needle)
                || String(entry.pid).contains(needle)
                || entry.command.lowercased().contains(needle)
                || entry.address.lowercased().contains(needle)
                || entry.formattedEndpoint.lowercased().contains(needle)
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
                StatusMessage(.success, text: message)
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
            if case .idle = portsState { loadPorts() }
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
            if case .loading(let filter) = portsState { portsState = .cancelled(filter) }
            if case .loading(let url) = locksState { locksState = .cancelled(url) }
        }
        .confirmationDialog(
            L("Quit \(pendingTermination?.command ?? "") (PID \(String(pendingTermination?.identity.pid ?? 0)))?"),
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
        .reportsActivity(portsState.isLoading || locksState.isLoading)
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
                .disabled(portsState.isLoading)
        }

        switch portsState {
        case .idle, .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .cancelled:
            Text(L("Scan cancelled.")).foregroundStyle(.secondary)
        case .failed(_, let failure):
            ErrorMessage(text: failure)
        case .loaded(_, let report):
            let visible = filteredPorts(from: report.entries)
            if let warning = report.warning {
                StatusMessage(.warning, text: warning)
            }
            Pane(L("Ports"), count: visible.count) {
                if visible.isEmpty {
                    Text(
                        report.entries.isEmpty
                            ? (report.warning != nil
                                ? L("No matching ports were reported, but the scan was incomplete.")
                                : L("No listening ports visible to your user account."))
                            : L("No ports match your filter.")
                    )
                    .foregroundStyle(.secondary)
                } else {
                    Table(of: NetworkPortEntry.self) {
                        TableColumn(L("Port")) { entry in
                            Text(verbatim: ":\(entry.port)")
                                .font(.callout.monospacedDigit().weight(.medium))
                        }
                        .width(min: 60, ideal: 72, max: 90)

                        TableColumn(L("Protocol")) { entry in
                            HStack(spacing: 6) {
                                Badge(text: entry.networkProtocol, tint: entry.networkProtocol == "TCP" ? .blue : .purple)
                                if !entry.ipVersion.isEmpty {
                                    Text(entry.ipVersion)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize()
                                }
                            }
                        }
                        .width(min: 96, ideal: 108, max: 124)

                        TableColumn(L("Process")) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.command)
                                    .fontWeight(.medium)
                                    .lineLimit(1)
                                Text(L("PID \(String(entry.pid))"))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                        .width(min: 110, ideal: 150)

                        TableColumn(L("Endpoint")) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.formattedEndpoint)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(entry.user)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        TableColumn(L("Actions")) { entry in
                            HStack(spacing: 8) {
                                InlineCopyButton(text: entry.formattedEndpoint)
                                if let identity = entry.processIdentity {
                                    Button(L("Quit")) {
                                        pendingTermination = PendingTermination(
                                            identity: identity,
                                            command: entry.command
                                        )
                                    }
                                    .controlSize(.small)
                                    .fixedSize()
                                    .disabled(portsState.isLoading)
                                }
                            }
                        }
                        .width(min: 88, ideal: 98, max: 112)
                    } rows: {
                        ForEach(visible) { entry in
                            TableRow(entry)
                                .contextMenu {
                                    Button(L("Copy")) {
                                        Clipboard.copy(entry.formattedEndpoint)
                                    }
                                    if let identity = entry.processIdentity {
                                        Button(L("Quit"), role: .destructive) {
                                            pendingTermination = PendingTermination(
                                                identity: identity,
                                                command: entry.command
                                            )
                                        }
                                        .disabled(portsState.isLoading)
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
    }

    @ViewBuilder
    private var locksContent: some View {
        let targetURL = locksState.targetURL
        DropZone(isEmpty: targetURL == nil, isTargeted: isTargeted, minHeight: 84) {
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
                    Image(systemName: "doc.badge.gearshape").font(.title).foregroundStyle(.tertiary)
                    Text(L("Drop a file, folder, or external volume")).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("Choose…"), action: chooseLockTarget)
                    .disabled(locksState.isLoading)
                if let targetURL {
                    Button(L("Refresh"), systemImage: "arrow.clockwise") { loadLocks(at: targetURL) }
                        .disabled(locksState.isLoading)
                }
            }
        }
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
                        .disabled(locksState.isLoading)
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
                StatusMessage(.warning, text: warning)
            }
            Pane(L("Open file handles"), count: report.entries.count) {
                if report.entries.isEmpty {
                    if report.warning != nil {
                        Text(L("No matching handles were reported, but the scan was incomplete."))
                            .foregroundStyle(.secondary)
                    } else {
                        StatusMessage(.success, text: L("No processes visible to your user account are holding this open."))
                    }
                } else {
                    Table(of: FileLockEntry.self) {
                        TableColumn(L("Process")) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.command)
                                    .fontWeight(.medium)
                                    .lineLimit(1)
                                Text(L("PID \(String(entry.pid))"))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                        .width(min: 110, ideal: 150)

                        TableColumn(L("FD")) { entry in
                            Text(entry.fd)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        .width(min: 48, ideal: 64, max: 80)

                        TableColumn(L("Path")) { entry in
                            Text(entry.path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(entry.path)
                        }

                        TableColumn(L("Action")) { entry in
                            if let identity = entry.processIdentity {
                                Button(L("Quit")) {
                                    pendingTermination = PendingTermination(
                                        identity: identity,
                                        command: entry.command
                                    )
                                }
                                .controlSize(.small)
                                .fixedSize()
                                .disabled(locksState.isLoading)
                            }
                        }
                        .width(min: 64, ideal: 72, max: 88)
                    } rows: {
                        ForEach(report.entries) { entry in
                            TableRow(entry)
                                .contextMenu {
                                    Button(L("Copy")) {
                                        Clipboard.copy(entry.path)
                                    }
                                    if let identity = entry.processIdentity {
                                        Button(L("Quit"), role: .destructive) {
                                            pendingTermination = PendingTermination(
                                                identity: identity,
                                                command: entry.command
                                            )
                                        }
                                        .disabled(locksState.isLoading)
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
    }

    private func cancelCurrentScan() {
        if tab == .ports {
            portsRequestID = UUID()
            portsTask?.cancel()
            if case .loading(let filter) = portsState {
                portsState = .cancelled(filter)
            }
        } else {
            locksRequestID = UUID()
            locksTask?.cancel()
            if case .loading(let url) = locksState {
                locksState = .cancelled(url)
            }
        }
    }

    private func loadPorts() {
        portsTask?.cancel()
        let requestID = UUID()
        let filter = protocolFilter
        portsRequestID = requestID
        portsState = .loading(filter)
        actionError = nil
        message = nil
        pendingTermination = nil
        portsTask = Task {
            do {
                let loaded = try await PortsAndLocks.listListeningPorts(filter: filter)
                guard portsRequestID == requestID else { return }
                portsState = .loaded(filter: filter, report: loaded)
            } catch is CancellationError {
                if portsRequestID == requestID {
                    portsState = .cancelled(filter)
                }
            } catch {
                guard portsRequestID == requestID else { return }
                portsState = .failed(filter: filter, message: error.localizedDescription)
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
        actionError = nil
        message = nil
        pendingTermination = nil
        locksTask = Task {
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
