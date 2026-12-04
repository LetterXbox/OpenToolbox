import OpenToolboxCore
import SwiftUI

struct LocalNetworkView: View {
    let tool: ToolDescriptor

    private enum Tab: String, CaseIterable, Identifiable {
        case dnsProxy
        case bonjour

        var id: String { rawValue }
        var title: String {
            switch self {
            case .dnsProxy: L("DNS & Proxy")
            case .bonjour: L("Bonjour Services")
            }
        }
    }

    private enum ConfigState {
        case idle
        case loading
        case loaded(LocalNetworkConfigReport)
        case failed(String)

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }
    }

    @State private var tab: Tab = .dnsProxy
    @State private var configState: ConfigState = .idle
    @State private var configTask: Task<Void, Never>?
    @State private var configRequestID = UUID()

    @State private var serviceTypeInput = "_http._tcp"
    @State private var browseHandle: BonjourBrowseHandle?
    @State private var discoveredServices: [BonjourDiscoveredService] = []
    @State private var bonjourError: String?
    @State private var hasScannedBonjour = false
    @State private var activeBonjourScanID = UUID()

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
                .frame(maxWidth: 300)

                Spacer()

                if tab == .dnsProxy {
                    Button(L("Refresh"), systemImage: "arrow.clockwise") { loadConfig() }
                        .disabled(configState.isLoading)
                }
            }

            if tab == .dnsProxy {
                dnsProxyContent
            } else {
                bonjourContent
            }
        }
        .onAppear {
            if case .idle = configState { loadConfig() }
        }
        .onDisappear {
            configRequestID = UUID()
            configTask?.cancel()
            if configState.isLoading { configState = .idle }
            stopBonjour()
        }
        .reportsActivity(configState.isLoading || browseHandle != nil)
    }

    @ViewBuilder
    private var dnsProxyContent: some View {
        switch configState {
        case .idle, .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ErrorMessage(text: message)
        case .loaded(let report):
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Pane(L("System proxy"), accessory: {
                        Badge(
                            text: report.proxy.hasActiveProxy ? L("Active") : L("Direct"),
                            tint: report.proxy.hasActiveProxy ? .orange : .green
                        )
                    }) {
                        MetricsGrid(rows: proxyRows(report.proxy))
                            .surfaceCard()
                    }

                    Pane(L("DNS resolvers"), count: report.resolvers.count) {
                        if report.resolvers.isEmpty {
                            Text(L("No DNS resolvers reported.")).foregroundStyle(.secondary)
                        } else {
                            let standardResolvers = report.resolvers.filter { $0.section != "Scoped" }
                            let scopedResolvers = report.resolvers.filter { $0.section == "Scoped" }
                            let showSectionHeaders = !standardResolvers.isEmpty && !scopedResolvers.isEmpty
                            VStack(alignment: .leading, spacing: 10) {
                                if !standardResolvers.isEmpty {
                                    if showSectionHeaders {
                                        Text(L("Standard"))
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    ForEach(standardResolvers) { resolver in
                                        resolverCard(resolver, showSectionBadge: false)
                                    }
                                }
                                if !scopedResolvers.isEmpty {
                                    if showSectionHeaders {
                                        Text(L("Scoped"))
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(.top, 4)
                                    }
                                    ForEach(scopedResolvers) { resolver in
                                        resolverCard(resolver, showSectionBadge: !showSectionHeaders)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var bonjourContent: some View {
        HStack(spacing: 8) {
            TextField(L("Service type"), text: $serviceTypeInput, prompt: Text(verbatim: "_http._tcp"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { startBonjour() }

            Menu(L("Common")) {
                ForEach(LocalNetworkInspector.commonBonjourTypes) { item in
                    Button("\(item.localizedTitle) (\(item.type))") {
                        serviceTypeInput = item.type
                        if browseHandle != nil { startBonjour() }
                    }
                }
            }
            .fixedSize()

            if browseHandle != nil {
                Button(L("Stop")) { stopBonjour() }
                ProgressView().controlSize(.small)
            } else {
                Button(L("Scan Local Network")) { startBonjour() }
                    .buttonStyle(.borderedProminent)
            }
        }

        if let bonjourError {
            ErrorMessage(text: bonjourError)
        }

        Pane(L("Discovered services"), count: discoveredServices.count) {
            if !hasScannedBonjour {
                Text(L("macOS may ask for Local Network permission."))
                    .foregroundStyle(.secondary)
            } else if discoveredServices.isEmpty {
                Text(browseHandle != nil ? L("Scanning local network…") : L("No services found."))
                    .foregroundStyle(.secondary)
            } else {
                Table(of: BonjourDiscoveredService.self) {
                    TableColumn(L("Name")) { service in
                        Text(service.name)
                            .fontWeight(.medium)
                            .lineLimit(1)
                    }
                    .width(min: 140, ideal: 200)

                    TableColumn(L("Service")) { service in
                        Text("\(service.type).\(service.domain)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                    }

                    TableColumn(L("Interfaces")) { service in
                        Text(service.interfaces.joined(separator: ", "))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .width(min: 80, ideal: 110)

                    TableColumn(L("Copy")) { service in
                        HStack {
                            Spacer(minLength: 0)
                            InlineCopyButton(text: "\(service.name).\(service.type).\(service.domain)")
                        }
                    }
                    .width(44)
                } rows: {
                    ForEach(discoveredServices) { service in
                        TableRow(service)
                            .contextMenu {
                                Button(L("Copy")) {
                                    Clipboard.copy("\(service.name).\(service.type).\(service.domain)")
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

    private func resolverCard(_ resolver: DNSResolverInfo, showSectionBadge: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(L("Resolver #\(String(resolver.number))")).fontWeight(.medium)
                if showSectionBadge, resolver.section == "Scoped" {
                    Badge(text: L("Scoped"), tint: .blue)
                }
                if let iface = resolver.interfaceName {
                    Text(iface)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !resolver.nameservers.isEmpty {
                    InlineCopyButton(text: resolver.nameservers.joined(separator: ", "))
                }
            }
            if let domain = resolver.domain {
                Text(L("Domain: \(domain)"))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            if !resolver.nameservers.isEmpty {
                Text(resolver.nameservers.joined(separator: ", "))
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
            }
            if !resolver.searchDomains.isEmpty {
                Text(L("Search: \(resolver.searchDomains.joined(separator: ", "))"))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .surfaceCard(padding: 10)
    }

    private func proxyRows(_ proxy: ProxyConfiguration) -> [(String, String?)] {
        var rows: [(String, String?)] = [
            (L("HTTP proxy"), formatEndpoint(enabled: proxy.httpEnabled, host: proxy.httpHost, port: proxy.httpPort)),
            (L("HTTPS proxy"), formatEndpoint(enabled: proxy.httpsEnabled, host: proxy.httpsHost, port: proxy.httpsPort)),
            (L("SOCKS proxy"), formatEndpoint(enabled: proxy.socksEnabled, host: proxy.socksHost, port: proxy.socksPort)),
            (L("Auto config (PAC)"), proxy.autoConfigEnabled ? (proxy.autoConfigURL ?? L("Enabled")) : L("Off")),
            (L("Auto discovery (WPAD)"), proxy.autoDiscoveryEnabled ? L("On") : L("Off")),
        ]
        if !proxy.exceptions.isEmpty {
            rows.append((L("Exceptions"), proxy.exceptions.joined(separator: ", ")))
        }
        return rows
    }

    private func formatEndpoint(enabled: Bool, host: String?, port: Int?) -> String {
        guard enabled else { return L("Off") }
        guard let host else { return L("Enabled") }
        return port.map { "\(host):\($0)" } ?? host
    }

    private func loadConfig() {
        configTask?.cancel()
        let requestID = UUID()
        configRequestID = requestID
        configState = .loading
        configTask = Task {
            do {
                let report = try await LocalNetworkInspector.readConfiguration()
                guard configRequestID == requestID else { return }
                configState = .loaded(report)
            } catch is CancellationError {
            } catch {
                guard configRequestID == requestID else { return }
                configState = .failed(error.localizedDescription)
            }
        }
    }

    private func startBonjour() {
        stopBonjour()
        bonjourError = nil
        discoveredServices = []
        hasScannedBonjour = true
        let scanID = UUID()
        activeBonjourScanID = scanID

        do {
            browseHandle = try LocalNetworkInspector.browseBonjour(
                serviceType: serviceTypeInput,
                onUpdate: { services in
                    Task { @MainActor in
                        guard activeBonjourScanID == scanID else { return }
                        discoveredServices = services
                    }
                },
                onError: { message in
                    Task { @MainActor in
                        guard activeBonjourScanID == scanID else { return }
                        bonjourError = message
                    }
                }
            )
        } catch {
            bonjourError = error.localizedDescription
        }
    }

    private func stopBonjour() {
        activeBonjourScanID = UUID()
        browseHandle?.stop()
        browseHandle = nil
    }
}
