import Foundation
import Network

public struct DNSResolverInfo: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let number: Int
    public let section: String
    public let domain: String?
    public let nameservers: [String]
    public let searchDomains: [String]
    public let interfaceName: String?
    public let flags: String?
    public let order: Int?

    public init(
        id: String,
        number: Int,
        section: String,
        domain: String?,
        nameservers: [String],
        searchDomains: [String],
        interfaceName: String?,
        flags: String?,
        order: Int?
    ) {
        self.id = id
        self.number = number
        self.section = section
        self.domain = domain
        self.nameservers = nameservers
        self.searchDomains = searchDomains
        self.interfaceName = interfaceName
        self.flags = flags
        self.order = order
    }
}

public struct ProxyConfiguration: Equatable, Sendable {
    public let httpEnabled: Bool
    public let httpHost: String?
    public let httpPort: Int?
    public let httpsEnabled: Bool
    public let httpsHost: String?
    public let httpsPort: Int?
    public let socksEnabled: Bool
    public let socksHost: String?
    public let socksPort: Int?
    public let autoConfigEnabled: Bool
    public let autoConfigURL: String?
    public let autoDiscoveryEnabled: Bool
    public let exceptions: [String]

    public var hasActiveProxy: Bool {
        httpEnabled || httpsEnabled || socksEnabled || autoConfigEnabled || autoDiscoveryEnabled
    }

    public init(
        httpEnabled: Bool = false,
        httpHost: String? = nil,
        httpPort: Int? = nil,
        httpsEnabled: Bool = false,
        httpsHost: String? = nil,
        httpsPort: Int? = nil,
        socksEnabled: Bool = false,
        socksHost: String? = nil,
        socksPort: Int? = nil,
        autoConfigEnabled: Bool = false,
        autoConfigURL: String? = nil,
        autoDiscoveryEnabled: Bool = false,
        exceptions: [String] = []
    ) {
        self.httpEnabled = httpEnabled
        self.httpHost = httpHost
        self.httpPort = httpPort
        self.httpsEnabled = httpsEnabled
        self.httpsHost = httpsHost
        self.httpsPort = httpsPort
        self.socksEnabled = socksEnabled
        self.socksHost = socksHost
        self.socksPort = socksPort
        self.autoConfigEnabled = autoConfigEnabled
        self.autoConfigURL = autoConfigURL
        self.autoDiscoveryEnabled = autoDiscoveryEnabled
        self.exceptions = exceptions
    }
}

public struct LocalNetworkConfigReport: Equatable, Sendable {
    public let resolvers: [DNSResolverInfo]
    public let proxy: ProxyConfiguration

    public init(resolvers: [DNSResolverInfo], proxy: ProxyConfiguration) {
        self.resolvers = resolvers
        self.proxy = proxy
    }
}

public struct BonjourServiceType: Equatable, Hashable, Identifiable, Sendable {
    public let type: String
    public let titleKey: String

    public var id: String { type }
    public var localizedTitle: String { coreLocalized(dynamicKey: titleKey) }

    public init(type: String, titleKey: String) {
        self.type = type
        self.titleKey = titleKey
    }
}

public struct BonjourDiscoveredService: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let type: String
    public let domain: String
    public let interfaces: [String]

    public init(name: String, type: String, domain: String, interfaces: [String]) {
        self.id = "\(name)|\(type)|\(domain)"
        self.name = name
        self.type = type
        self.domain = domain
        self.interfaces = interfaces
    }
}

public enum LocalNetworkError: Error, Equatable, LocalizedError {
    case invalidBonjourServiceType(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBonjourServiceType(let value):
            coreLocalized("“\(value)” is not a valid Bonjour service type (expected e.g. _http._tcp).")
        }
    }
}

public enum LocalNetworkInspector {
    private static let scutil = "/usr/sbin/scutil"

    public static let commonBonjourTypes: [BonjourServiceType] = [
        BonjourServiceType(type: "_http._tcp", titleKey: "HTTP"),
        BonjourServiceType(type: "_https._tcp", titleKey: "HTTPS"),
        BonjourServiceType(type: "_ssh._tcp", titleKey: "SSH"),
        BonjourServiceType(type: "_smb._tcp", titleKey: "SMB File Sharing"),
        BonjourServiceType(type: "_airplay._tcp", titleKey: "AirPlay"),
        BonjourServiceType(type: "_ipp._tcp", titleKey: "Printers (IPP)"),
        BonjourServiceType(type: "_rfb._tcp", titleKey: "Screen Sharing"),
        BonjourServiceType(type: "_sftp-ssh._tcp", titleKey: "SFTP"),
        BonjourServiceType(type: "_hap._tcp", titleKey: "HomeKit"),
    ]

    public static func normalizeBonjourServiceType(_ raw: String) throws -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasSuffix(".") { trimmed.removeLast() }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts[0].hasPrefix("_"), parts[0].count >= 2, parts[0].count <= 16,
              parts[1] == "_tcp" || parts[1] == "_udp"
        else {
            throw LocalNetworkError.invalidBonjourServiceType(raw)
        }
        let serviceLabel = parts[0].dropFirst()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        guard serviceLabel.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }) else {
            throw LocalNetworkError.invalidBonjourServiceType(raw)
        }
        return trimmed
    }

    @MainActor
    public static func readConfiguration() async throws -> LocalNetworkConfigReport {
        async let dnsData = MacUtilityCommand.run(scutil, arguments: ["--dns"])
        async let proxyData = MacUtilityCommand.run(scutil, arguments: ["--proxy"])
        let (dns, proxy) = try await (dnsData, proxyData)
        let resolvers = parseDNS(String(decoding: dns, as: UTF8.self))
        let proxyConfig = parseProxy(String(decoding: proxy, as: UTF8.self))
        return LocalNetworkConfigReport(resolvers: resolvers, proxy: proxyConfig)
    }

    public static func parseDNS(_ output: String) -> [DNSResolverInfo] {
        var resolvers: [DNSResolverInfo] = []
        var section = "Standard"

        var activeNumber: Int?
        var domain: String?
        var nameservers: [String] = []
        var searchDomains: [String] = []
        var interfaceName: String?
        var flags: String?
        var order: Int?

        func flush() {
            defer {
                activeNumber = nil
                domain = nil
                nameservers = []
                searchDomains = []
                interfaceName = nil
                flags = nil
                order = nil
            }
            guard let number = activeNumber else { return }
            let id = "\(section)-\(number)-\(resolvers.count)"
            resolvers.append(DNSResolverInfo(
                id: id,
                number: number,
                section: section,
                domain: domain,
                nameservers: nameservers,
                searchDomains: searchDomains,
                interfaceName: interfaceName,
                flags: flags,
                order: order
            ))
        }

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if trimmed == "DNS configuration" {
                flush()
                section = "Standard"
                continue
            }
            if trimmed.hasPrefix("DNS configuration (for scoped queries)") {
                flush()
                section = "Scoped"
                continue
            }
            if trimmed.hasPrefix("resolver #") {
                flush()
                let numString = trimmed.dropFirst("resolver #".count).prefix { $0.isNumber }
                activeNumber = Int(numString)
                continue
            }
            guard activeNumber != nil, let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }

            if key == "domain" {
                domain = value
            } else if key.hasPrefix("nameserver[") {
                nameservers.append(value)
            } else if key.hasPrefix("search domain[") {
                searchDomains.append(value)
            } else if key == "if_index" {
                if let open = value.firstIndex(of: "("), let close = value.firstIndex(of: ")"), open < close {
                    interfaceName = String(value[value.index(after: open)..<close])
                } else {
                    interfaceName = value
                }
            } else if key == "flags" {
                flags = value
            } else if key == "order" {
                order = Int(value)
            }
        }
        flush()

        return resolvers
    }

    public static func parseProxy(_ output: String) -> ProxyConfiguration {
        var values: [String: String] = [:]
        var exceptions: [String] = []
        var inExceptions = false

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed == "<dictionary> {" { continue }
            if trimmed == "}" {
                inExceptions = false
                continue
            }
            if trimmed.hasPrefix("ExceptionsList : <array>") {
                inExceptions = true
                continue
            }
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if inExceptions {
                if !value.isEmpty { exceptions.append(value) }
            } else if !value.isEmpty {
                values[key] = value
            }
        }

        return ProxyConfiguration(
            httpEnabled: values["HTTPEnable"] == "1",
            httpHost: values["HTTPProxy"],
            httpPort: values["HTTPPort"].flatMap(Int.init),
            httpsEnabled: values["HTTPSEnable"] == "1",
            httpsHost: values["HTTPSProxy"],
            httpsPort: values["HTTPSPort"].flatMap(Int.init),
            socksEnabled: values["SOCKSEnable"] == "1",
            socksHost: values["SOCKSProxy"],
            socksPort: values["SOCKSPort"].flatMap(Int.init),
            autoConfigEnabled: values["ProxyAutoConfigEnable"] == "1",
            autoConfigURL: values["ProxyAutoConfigURLString"],
            autoDiscoveryEnabled: values["ProxyAutoDiscoveryEnable"] == "1",
            exceptions: exceptions
        )
    }

    public static func browseBonjour(
        serviceType: String,
        onUpdate: @escaping @Sendable ([BonjourDiscoveredService]) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) throws -> BonjourBrowseHandle {
        let normalized = try normalizeBonjourServiceType(serviceType)
        let descriptor = NWBrowser.Descriptor.bonjour(type: normalized, domain: "local.")
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: descriptor, using: parameters)
        let queue = DispatchQueue(label: "OpenToolbox.BonjourBrowser.\(normalized)")

        browser.browseResultsChangedHandler = { results, _ in
            let services: [BonjourDiscoveredService] = results.compactMap { result in
                guard case .service(let name, let type, let domain, _) = result.endpoint else { return nil }
                let interfaces = result.interfaces.map(\.name).sorted()
                return BonjourDiscoveredService(name: name, type: type, domain: domain, interfaces: interfaces)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            onUpdate(services)
        }

        browser.stateUpdateHandler = { state in
            switch state {
            case .failed(let error):
                onError(error.localizedDescription)
            case .waiting(let error):
                onError(error.localizedDescription)
            default:
                break
            }
        }

        browser.start(queue: queue)
        return BonjourBrowseHandle(browser: browser)
    }
}

public final class BonjourBrowseHandle: @unchecked Sendable {
    private let browser: NWBrowser

    fileprivate init(browser: NWBrowser) {
        self.browser = browser
    }

    public func stop() {
        browser.cancel()
    }

    deinit {
        browser.cancel()
    }
}
