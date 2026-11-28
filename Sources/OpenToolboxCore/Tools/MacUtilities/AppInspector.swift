import Foundation

public enum AppInspectionTargetKind: String, Equatable, Hashable, Sendable {
    case application
    case package
    case diskImage
    case binary

    public var localizedTitle: String {
        switch self {
        case .application: coreLocalized("Application")
        case .package: coreLocalized("Installer Package")
        case .diskImage: coreLocalized("Disk Image")
        case .binary: coreLocalized("Binary")
        }
    }
}

public struct ArchitectureInfo: Equatable, Hashable, Sendable {
    public let architectures: [String]

    public var summary: String {
        let hasARM64 = architectures.contains { $0.hasPrefix("arm64") }
        let hasIntel = architectures.contains("x86_64") || architectures.contains("x86_64h")
        if hasARM64 && hasIntel {
            return coreLocalized("Universal (Apple Silicon & Intel)")
        }
        if hasARM64 {
            return coreLocalized("Apple Silicon (\(architectures.joined(separator: ", ")))")
        }
        if hasIntel {
            return coreLocalized("Intel (\(architectures.joined(separator: ", ")))")
        }
        return architectures.joined(separator: ", ")
    }

    public init(architectures: [String]) {
        self.architectures = architectures
    }
}

public enum SignatureKind: Equatable, Hashable, Sendable {
    case signed
    case adHoc
    case unsigned
    case unavailable

    public var localizedTitle: String {
        switch self {
        case .signed: coreLocalized("Signed")
        case .adHoc: coreLocalized("Ad-hoc Signed")
        case .unsigned: coreLocalized("Unsigned")
        case .unavailable: coreLocalized("Unavailable")
        }
    }
}

public struct CodeSignatureInfo: Equatable, Sendable {
    public let kind: SignatureKind
    public let identifier: String?
    public let format: String?
    public let teamIdentifier: String?
    public let authorities: [String]
    public let flags: [String]
    public let isHardenedRuntime: Bool?
    public let timestamp: String?
    public let isVerified: Bool?
    public let verificationDetail: String?

    public init(
        kind: SignatureKind,
        identifier: String? = nil,
        format: String? = nil,
        teamIdentifier: String? = nil,
        authorities: [String] = [],
        flags: [String] = [],
        isHardenedRuntime: Bool? = nil,
        timestamp: String? = nil,
        isVerified: Bool? = nil,
        verificationDetail: String? = nil
    ) {
        self.kind = kind
        self.identifier = identifier
        self.format = format
        self.teamIdentifier = teamIdentifier
        self.authorities = authorities
        self.flags = flags
        self.isHardenedRuntime = isHardenedRuntime
        self.timestamp = timestamp
        self.isVerified = isVerified
        self.verificationDetail = verificationDetail
    }
}

public enum GatekeeperVerdict: Equatable, Hashable, Sendable {
    case accepted
    case rejected
    case error
}

public struct GatekeeperAssessment: Equatable, Sendable {
    public let verdict: GatekeeperVerdict
    public let source: String?
    public let origin: String?
    public let detail: String

    public init(verdict: GatekeeperVerdict, source: String?, origin: String?, detail: String) {
        self.verdict = verdict
        self.source = source
        self.origin = origin
        self.detail = detail
    }
}

public struct GatekeeperCheckResult: Equatable, Sendable {
    public let assessment: GatekeeperAssessment
    public let packageSignature: CodeSignatureInfo?

    public init(assessment: GatekeeperAssessment, packageSignature: CodeSignatureInfo? = nil) {
        self.assessment = assessment
        self.packageSignature = packageSignature
    }
}

public struct EntitlementEntry: Equatable, Hashable, Identifiable, Sendable {
    public let key: String
    public let value: String

    public var id: String { key }

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public enum EntitlementsStatus: Equatable, Sendable {
    case notApplicable
    case loaded
    case unavailable(String?)
}

public struct AppInspectionReport: Equatable, Sendable {
    public let url: URL
    public let name: String
    public let targetKind: AppInspectionTargetKind
    public let bundleIdentifier: String?
    public let version: String?
    public let buildNumber: String?
    public let minimumMacOS: String?
    public let architecture: ArchitectureInfo?
    public let signature: CodeSignatureInfo?
    public let entitlementsStatus: EntitlementsStatus
    public let entitlements: [EntitlementEntry]
    public let entitlementsXML: String?

    public init(
        url: URL,
        name: String,
        targetKind: AppInspectionTargetKind,
        bundleIdentifier: String?,
        version: String?,
        buildNumber: String?,
        minimumMacOS: String?,
        architecture: ArchitectureInfo?,
        signature: CodeSignatureInfo?,
        entitlementsStatus: EntitlementsStatus = .loaded,
        entitlements: [EntitlementEntry],
        entitlementsXML: String?
    ) {
        self.url = url
        self.name = name
        self.targetKind = targetKind
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.buildNumber = buildNumber
        self.minimumMacOS = minimumMacOS
        self.architecture = architecture
        self.signature = signature
        self.entitlementsStatus = entitlementsStatus
        self.entitlements = entitlements
        self.entitlementsXML = entitlementsXML
    }
}

public enum AppInspectorError: Error, Equatable, LocalizedError {
    case itemNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .itemNotFound(let path):
            coreLocalized("“\(path)” could not be found.")
        }
    }
}

public enum AppInspector {
    private static let codesign = "/usr/bin/codesign"
    private static let spctl = "/usr/sbin/spctl"
    private static let lipo = "/usr/bin/lipo"
    private static let pkgutil = "/usr/sbin/pkgutil"

    public static func detectTargetKind(at url: URL) -> AppInspectionTargetKind {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "app": return .application
        case "pkg", "mpkg": return .package
        case "dmg": return .diskImage
        default:
            if Bundle(url: url)?.executableURL != nil {
                return .application
            }
            return .binary
        }
    }

    @MainActor
    public static func inspect(at url: URL) async throws -> AppInspectionReport {
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else {
            throw AppInspectorError.itemNotFound(standardized.path)
        }

        let kind = detectTargetKind(at: standardized)
        let bundle = (kind == .application) ? Bundle(url: standardized) : nil
        let name = FileManager.default.displayName(atPath: standardized.path)
        let bundleID = bundle?.bundleIdentifier
        let version = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let buildNumber = bundle?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let minimumMacOS = bundle?.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String

        let executablePath: String? = switch kind {
        case .application: bundle?.executableURL?.path
        case .binary: standardized.path
        case .package, .diskImage: nil
        }

        var architecture: ArchitectureInfo?
        if let executablePath {
            let lipoResult = try await MacUtilityCommand.execute(lipo, arguments: ["-archs", executablePath])
            if lipoResult.status == 0 {
                architecture = parseArchitectures(String(decoding: lipoResult.stdout, as: UTF8.self))
            }
        }

        let signature: CodeSignatureInfo?
        if kind == .package {
            // pkgutil --check-signature can trigger online notarization lookups, so it runs on demand.
            signature = nil
        } else {
            let detailResult = try await MacUtilityCommand.execute(
                codesign, arguments: ["-dv", "--verbose=4", standardized.path]
            )
            let detailText = String(decoding: detailResult.stderr, as: UTF8.self)
            var parsed = parseCodesignDetails(detailText, exitStatus: detailResult.status)

            if parsed.kind == .signed || parsed.kind == .adHoc {
                let verifyResult = try await MacUtilityCommand.execute(
                    codesign, arguments: ["--verify", "--strict", standardized.path]
                )
                let verifyDetail = String(decoding: verifyResult.stderr, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                parsed = CodeSignatureInfo(
                    kind: parsed.kind,
                    identifier: parsed.identifier,
                    format: parsed.format,
                    teamIdentifier: parsed.teamIdentifier,
                    authorities: parsed.authorities,
                    flags: parsed.flags,
                    isHardenedRuntime: parsed.isHardenedRuntime,
                    timestamp: parsed.timestamp,
                    isVerified: verifyResult.status == 0,
                    verificationDetail: verifyDetail.isEmpty ? nil : verifyDetail
                )
            }
            signature = parsed
        }

        var entitlementsStatus: EntitlementsStatus = .notApplicable
        var entitlements: [EntitlementEntry] = []
        var entitlementsXML: String?
        if kind == .application || kind == .binary {
            switch signature?.kind {
            case .signed, .adHoc:
                let entResult = try await MacUtilityCommand.execute(
                    codesign, arguments: ["-d", "--entitlements", "-", "--xml", standardized.path]
                )
                let classified = classifyEntitlementsOutput(
                    exitStatus: entResult.status,
                    stdout: entResult.stdout,
                    stderr: entResult.stderr
                )
                entitlementsStatus = classified.status
                entitlements = classified.entries
                entitlementsXML = classified.xml
            case .unsigned:
                entitlementsStatus = .loaded
            case .unavailable, nil:
                entitlementsStatus = .unavailable(signature?.verificationDetail)
            }
        }

        return AppInspectionReport(
            url: standardized,
            name: name,
            targetKind: kind,
            bundleIdentifier: bundleID,
            version: version,
            buildNumber: buildNumber,
            minimumMacOS: minimumMacOS,
            architecture: architecture,
            signature: signature,
            entitlementsStatus: entitlementsStatus,
            entitlements: entitlements,
            entitlementsXML: entitlementsXML
        )
    }

    @MainActor
    public static func assessGatekeeper(
        at url: URL,
        kind: AppInspectionTargetKind
    ) async throws -> GatekeeperCheckResult {
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else {
            throw AppInspectorError.itemNotFound(standardized.path)
        }

        var packageSignature: CodeSignatureInfo?
        if kind == .package {
            let pkgResult = try await MacUtilityCommand.execute(
                pkgutil, arguments: ["--check-signature", standardized.path]
            )
            let combined = String(decoding: pkgResult.stdout, as: UTF8.self)
                + "\n"
                + String(decoding: pkgResult.stderr, as: UTF8.self)
            packageSignature = parsePkgutilSignature(combined, exitStatus: pkgResult.status)
        }

        let spctlArgs: [String] = switch kind {
        case .application, .binary: ["-a", "-t", "exec", "-vv", standardized.path]
        case .package: ["-a", "-t", "install", "-vv", standardized.path]
        case .diskImage: ["-a", "-t", "open", "--context", "context:primary-signature", "-vv", standardized.path]
        }
        let spctlResult = try await MacUtilityCommand.execute(spctl, arguments: spctlArgs)
        let spctlText = String(decoding: spctlResult.stderr, as: UTF8.self)
            + (spctlResult.stdout.isEmpty ? "" : "\n" + String(decoding: spctlResult.stdout, as: UTF8.self))
        let assessment = parseSpctl(spctlText, exitStatus: spctlResult.status)
        return GatekeeperCheckResult(assessment: assessment, packageSignature: packageSignature)
    }

    public static func parseArchitectures(_ output: String) -> ArchitectureInfo? {
        let archs = output.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !archs.isEmpty else { return nil }
        return ArchitectureInfo(architectures: archs)
    }

    public static func parseCodesignDetails(_ stderr: String, exitStatus: Int32?) -> CodeSignatureInfo {
        let trimmedStderr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)

        if exitStatus != 0 {
            let hasUnsignedDiagnostic = stderr
                .split(whereSeparator: \.isNewline)
                .contains { rawLine in
                    let line = rawLine.trimmingCharacters(in: .whitespaces)
                    return line.hasSuffix(": code object is not signed at all")
                        || line == "code object is not signed at all"
                }
            if hasUnsignedDiagnostic {
                return CodeSignatureInfo(kind: .unsigned)
            }
            return CodeSignatureInfo(
                kind: .unavailable,
                verificationDetail: trimmedStderr.isEmpty ? nil : trimmedStderr
            )
        }

        var identifier: String?
        var format: String?
        var teamID: String?
        var authorities: [String] = []
        var flags: [String] = []
        var timestamp: String?
        var isAdHoc = false

        for rawLine in stderr.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let value = valueAfter("Identifier=", in: line) {
                identifier = value
            } else if let value = valueAfter("Format=", in: line) {
                format = value
            } else if let value = valueAfter("TeamIdentifier=", in: line) {
                if value.lowercased() != "not set" {
                    teamID = value
                }
            } else if let value = valueAfter("Authority=", in: line) {
                authorities.append(value)
            } else if let value = valueAfter("Signature=", in: line) {
                if value.lowercased() == "adhoc" {
                    isAdHoc = true
                }
            } else if let value = valueAfter("Timestamp=", in: line) {
                timestamp = value
            } else if let value = valueAfter("Signed Time=", in: line), timestamp == nil {
                timestamp = value
            } else if line.hasPrefix("CodeDirectory"),
                      let flagsRange = line.range(of: "flags=")
            {
                let rest = line[flagsRange.upperBound...]
                if let open = rest.firstIndex(of: "("), let close = rest.firstIndex(of: ")"), open < close {
                    let inside = rest[rest.index(after: open)..<close]
                    flags = inside.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    if flags.contains("adhoc") { isAdHoc = true }
                }
            }
        }

        guard identifier != nil || !authorities.isEmpty || isAdHoc || format != nil else {
            return CodeSignatureInfo(
                kind: .unavailable,
                verificationDetail: trimmedStderr.isEmpty ? nil : trimmedStderr
            )
        }

        let kind: SignatureKind = isAdHoc ? .adHoc : .signed
        return CodeSignatureInfo(
            kind: kind,
            identifier: identifier,
            format: format,
            teamIdentifier: teamID,
            authorities: authorities,
            flags: flags,
            isHardenedRuntime: flags.contains("runtime"),
            timestamp: timestamp
        )
    }

    public static func parsePkgutilSignature(_ output: String, exitStatus: Int32?) -> CodeSignatureInfo {
        var statusValue: String?
        var authorities: [String] = []
        var inCertChain = false
        var certChainHeaderIndent = 0

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let lineString = String(rawLine)
            let leadingSpaces = lineString.prefix { $0 == " " || $0 == "\t" }.count
            let trimmed = lineString.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if let value = valueAfter("Status:", in: trimmed) {
                statusValue = value
                inCertChain = false
            } else if trimmed == "Certificate Chain:" {
                inCertChain = true
                certChainHeaderIndent = leadingSpaces
            } else if inCertChain {
                if leadingSpaces <= certChainHeaderIndent && trimmed.hasSuffix(":") {
                    inCertChain = false
                } else if let dotRange = trimmed.range(of: ". "),
                          !trimmed[..<dotRange.lowerBound].isEmpty,
                          trimmed[..<dotRange.lowerBound].allSatisfy(\.isNumber)
                {
                    let cert = String(trimmed[dotRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !cert.isEmpty { authorities.append(cert) }
                }
            }
        }

        guard let statusValue else {
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return CodeSignatureInfo(
                kind: .unavailable,
                format: "XAR Installer Package",
                isVerified: nil,
                verificationDetail: trimmed.isEmpty ? nil : trimmed
            )
        }

        let lowerStatus = statusValue.lowercased()
        if lowerStatus.contains("unsigned") || lowerStatus.contains("no signature") || lowerStatus.contains("not signed") {
            return CodeSignatureInfo(
                kind: .unsigned,
                format: "XAR Installer Package",
                authorities: authorities,
                isVerified: nil,
                verificationDetail: statusValue
            )
        }

        let isNegativeStatus = lowerStatus.contains("invalid")
            || lowerStatus.contains("expired")
            || lowerStatus.contains("revoked")
            || lowerStatus.contains("untrusted")

        return CodeSignatureInfo(
            kind: .signed,
            format: "XAR Installer Package",
            authorities: authorities,
            isVerified: exitStatus == 0 && !isNegativeStatus,
            verificationDetail: statusValue
        )
    }

    public static func parseSpctl(_ output: String, exitStatus: Int32?) -> GatekeeperAssessment {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        var source: String?
        var origin: String?
        var hasAcceptedLine = false
        var hasRejectedLine = false

        for rawLine in trimmed.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasSuffix(": accepted") {
                hasAcceptedLine = true
            } else if line.hasSuffix(": rejected") || line.contains(": rejected (") {
                hasRejectedLine = true
            } else if let value = valueAfter("source=", in: line) {
                source = value
            } else if let value = valueAfter("origin=", in: line) {
                origin = value
            }
        }

        let verdict: GatekeeperVerdict
        switch exitStatus {
        case 0:
            verdict = hasRejectedLine ? .error : (hasAcceptedLine || source != nil ? .accepted : .error)
        case 3:
            verdict = .rejected
        default:
            verdict = .error
        }

        return GatekeeperAssessment(
            verdict: verdict,
            source: source,
            origin: origin,
            detail: trimmed
        )
    }

    static func classifyEntitlementsOutput(
        exitStatus: Int32?,
        stdout: Data,
        stderr: Data
    ) -> (status: EntitlementsStatus, entries: [EntitlementEntry], xml: String?) {
        guard exitStatus == 0 else {
            let detail = String(decoding: stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (.unavailable(detail.isEmpty ? nil : detail), [], nil)
        }
        let trimmed = String(decoding: stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return (.loaded, [], nil)
        }
        guard let raw = try? PropertyListSerialization.propertyList(from: stdout, format: nil),
              let dict = raw as? [String: Any]
        else {
            return (.unavailable(coreLocalized("Could not parse entitlements plist output.")), [], nil)
        }
        let entries = dict.keys.sorted().map { key in
            EntitlementEntry(key: key, value: describeEntitlementValue(dict[key]))
        }
        return (.loaded, entries, trimmed)
    }

    public static func parseEntitlements(_ data: Data) -> (entries: [EntitlementEntry], xml: String?) {
        let xml = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = raw as? [String: Any]
        else {
            return ([], xml.isEmpty ? nil : xml)
        }

        let entries = dict.keys.sorted().map { key in
            EntitlementEntry(key: key, value: describeEntitlementValue(dict[key]))
        }
        return (entries, xml.isEmpty ? nil : xml)
    }

    private static func describeEntitlementValue(_ value: Any?) -> String {
        switch value {
        case let flag as Bool:
            return flag ? "true" : "false"
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        case let text as String:
            return text
        case let array as [Any]:
            return array.map { describeEntitlementValue($0) }.joined(separator: ", ")
        case let dict as [String: Any]:
            return dict.keys.sorted().map { "\($0): \(describeEntitlementValue(dict[$0]))" }.joined(separator: "; ")
        default:
            return String(describing: value ?? "")
        }
    }

    private static func valueAfter(_ prefix: String, in line: String) -> String? {
        guard line.hasPrefix(prefix) else { return nil }
        let value = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}
