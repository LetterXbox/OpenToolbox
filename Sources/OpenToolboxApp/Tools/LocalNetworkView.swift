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
                        MacUtilityMetrics(rows: proxyRows(report.proxy))
                    }

                    Pane(L("DNS resolvers"), accessory: {
                        Badge(text: L("\(report.resolvers.count)"), tint: .secondary)
                    }) {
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
                                        resolverCard(resolver, showSectionBadge: !showSectionHeaders)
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
        HStack {
            TextField(L("Service type (e.g. _http._tcp, _ssh._tcp)"), text: $serviceTypeInput)
                .textFieldStyle(.roundedBorder)
                .onSubmit { startBonjour() }

            if browseHandle != nil {
                Button(L("Stop")) { stopBonjour() }
                ProgressView().controlSize(.small)
            } else {
                Button(L("Scan Local Network")) { startBonjour() }
                    .buttonStyle(.borderedProminent)
            }
        }

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(LocalNetworkInspector.commonBonjourTypes) { item in
                    Button {
                        serviceTypeInput = item.type
                        if browseHandle != nil { startBonjour() }
                    } label: {
                        Text("\(item.localizedTitle) (\(item.type))")
                    }
                    .buttonStyle(.bordered)
                    .tint(serviceTypeInput == item.type ? .accentColor : nil)
                }
            }
        }

        if let bonjourError {
            ErrorMessage(text: bonjourError)
        }

        Pane(L("Discovered services"), accessory: {
            Badge(text: L("\(discoveredServices.count)"), tint: discoveredServices.isEmpty ? .secondary : .green)
        }) {
            if !hasScannedBonjour {
                Text(L("Click Scan Local Network to browse Bonjour services on your LAN. macOS may prompt for Local Network permission."))
                    .foregroundStyle(.secondary)
            } else if discoveredServices.isEmpty {
                Text(browseHandle != nil ? L("Scanning local network…") : L("No services found."))
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(discoveredServices) { service in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(service.name).fontWeight(.medium)
                                    Text("\(service.type).\(service.domain)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                Spacer()
                                ForEach(service.interfaces, id: \.self) { iface in
                                    Badge(text: iface, tint: .secondary)
                                }
                                InlineCopyButton(text: "\(service.name).\(service.type).\(service.domain)")
                            }
                            .padding(10)
                            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
    }

    private func resolverCard(_ resolver: DNSResolverInfo, showSectionBadge: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(L("Resolver #\(String(resolver.number))")).fontWeight(.medium)
                if showSectionBadge {
                    Badge(
                        text: resolver.section == "Scoped" ? L("Scoped") : L("Standard"),
                        tint: resolver.section == "Scoped" ? .blue : .secondary
                    )
                }
                if let iface = resolver.interfaceName {
                    Badge(text: iface, tint: .secondary)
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
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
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
