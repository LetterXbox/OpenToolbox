import Foundation

public struct PackageComponentInfo: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let identifier: String
    public let version: String?
    public let installLocation: String?
    public let payloadFileCount: Int?
    public let payloadKB: Int?
    public let files: [String]

    public init(
        identifier: String,
        version: String?,
        installLocation: String?,
        payloadFileCount: Int?,
        payloadKB: Int?,
        files: [String]
    ) {
        self.id = "\(identifier)-\(installLocation ?? "")"
        self.identifier = identifier
        self.version = version
        self.installLocation = installLocation
        self.payloadFileCount = payloadFileCount
        self.payloadKB = payloadKB
        self.files = files
    }
}

public struct PackageFileInspection: Equatable, Sendable {
    public let url: URL
    public let components: [PackageComponentInfo]

    public var totalFiles: Int {
        components.reduce(0) { $0 + $1.files.count }
    }

    public init(url: URL, components: [PackageComponentInfo]) {
        self.url = url
        self.components = components
    }
}

public struct InstalledReceiptDetails: Equatable, Sendable {
    public let packageID: String
    public let version: String?
    public let volume: String?
    public let installLocation: String?
    public let installDate: Date?
    public let files: [String]

    public init(
        packageID: String,
        version: String?,
        volume: String?,
        installLocation: String?,
        installDate: Date?,
        files: [String]
    ) {
        self.packageID = packageID
        self.version = version
        self.volume = volume
        self.installLocation = installLocation
        self.installDate = installDate
        self.files = files
    }
}

public enum PackageInspectorError: Error, Equatable, LocalizedError {
    case invalidPackageFile(String)
    case invalidReceiptID(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPackageFile(let name):
            coreLocalized("“\(name)” is not a valid installer package.")
        case .invalidReceiptID(let id):
            coreLocalized("“\(id)” is not a valid package receipt identifier.")
        }
    }
}

public enum PackageInspector {
    private static let pkgutil = "/usr/sbin/pkgutil"
    private static let lsbom = "/usr/bin/lsbom"

    public static func isValidReceiptID(_ id: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_@+"))
        return !id.isEmpty
            && !id.hasPrefix("-")
            && id.count <= 255
            && id.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
    }

    @MainActor
    public static func inspectPackageFile(at url: URL) async throws -> PackageFileInspection {
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path),
              ["pkg", "mpkg"].contains(standardized.pathExtension.lowercased())
        else {
            throw PackageInspectorError.invalidPackageFile(standardized.lastPathComponent)
        }

        let stagingRoot = FileManager.default.temporaryDirectory
            .appending(path: "OpenToolbox-PKG-\(UUID().uuidString)", directoryHint: .isDirectory)
        let expandedDir = stagingRoot.appending(path: "expanded", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        // pkgutil --expand reads only package metadata and Bom archives without running scripts or extracting payloads.
        _ = try await MacUtilityCommand.run(pkgutil, arguments: ["--expand", standardized.path, expandedDir.path])

        let componentDirs = findComponentDirectories(under: expandedDir)
        var components: [PackageComponentInfo] = []

        for dir in componentDirs {
            let infoURL = dir.appending(path: "PackageInfo", directoryHint: .notDirectory)
            let bomURL = dir.appending(path: "Bom", directoryHint: .notDirectory)

            let parsedInfo = (try? Data(contentsOf: infoURL)).flatMap(parsePackageInfoXML)
            var files: [String] = []
            if FileManager.default.fileExists(atPath: bomURL.path) {
                let bomData = try await MacUtilityCommand.run(lsbom, arguments: ["-s", bomURL.path])
                files = parseLsbomOutput(String(decoding: bomData, as: UTF8.self))
            }

            let identifier = parsedInfo?.identifier ?? dir.lastPathComponent
            components.append(PackageComponentInfo(
                identifier: identifier,
                version: parsedInfo?.version,
                installLocation: parsedInfo?.installLocation,
                payloadFileCount: parsedInfo?.payloadFileCount,
                payloadKB: parsedInfo?.payloadKB,
                files: files
            ))
        }

        return PackageFileInspection(
            url: standardized,
            components: components.sorted {
                $0.identifier.localizedStandardCompare($1.identifier) == .orderedAscending
            }
        )
    }

    @MainActor
    public static func listInstalledReceipts() async throws -> [String] {
        let data = try await MacUtilityCommand.run(pkgutil, arguments: ["--pkgs"])
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    @MainActor
    public static func inspectInstalledReceipt(_ packageID: String) async throws -> InstalledReceiptDetails {
        guard isValidReceiptID(packageID) else {
            throw PackageInspectorError.invalidReceiptID(packageID)
        }
        async let infoData = MacUtilityCommand.run(pkgutil, arguments: ["--pkg-info-plist", packageID])
        async let filesData = MacUtilityCommand.run(pkgutil, arguments: ["--files", packageID])
        let (plist, filesOutput) = try await (infoData, filesData)
        return parseInstalledReceipt(
            packageID: packageID,
            infoPlist: plist,
            filesOutput: String(decoding: filesOutput, as: UTF8.self)
        )
    }

    struct ParsedPackageInfo: Equatable, Sendable {
        let identifier: String?
        let version: String?
        let installLocation: String?
        let payloadFileCount: Int?
        let payloadKB: Int?
    }

    static func parsePackageInfoXML(_ data: Data) -> ParsedPackageInfo? {
        let delegate = PackageInfoXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        return ParsedPackageInfo(
            identifier: delegate.identifier,
            version: delegate.version,
            installLocation: delegate.installLocation,
            payloadFileCount: delegate.payloadFileCount,
            payloadKB: delegate.payloadKB
        )
    }

    public static func parseLsbomOutput(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "." }
            .map { path in
                if path.hasPrefix("./") {
                    return String(path.dropFirst(2))
                }
                return path
            }
    }

    static func parseInstalledReceipt(
        packageID: String,
        infoPlist: Data,
        filesOutput: String
    ) -> InstalledReceiptDetails {
        let dict = (try? PropertyListSerialization.propertyList(from: infoPlist, format: nil)) as? [String: Any]
        let version = dict?["pkg-version"] as? String
        let volume = dict?["volume"] as? String
        let location = dict?["install-location"] as? String
        let installTime = (dict?["install-time"] as? NSNumber)?.doubleValue
        let date = installTime.map { Date(timeIntervalSince1970: $0) }
        let files = filesOutput
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        return InstalledReceiptDetails(
            packageID: packageID,
            version: version,
            volume: volume,
            installLocation: location,
            installDate: date,
            files: files
        )
    }

    private static func findComponentDirectories(under expandedDir: URL) -> [URL] {
        let fm = FileManager.default
        if fm.fileExists(atPath: expandedDir.appending(path: "PackageInfo").path)
            || fm.fileExists(atPath: expandedDir.appending(path: "Bom").path)
        {
            return [expandedDir]
        }
        guard let children = try? fm.contentsOfDirectory(
            at: expandedDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return children.filter { child in
            fm.fileExists(atPath: child.appending(path: "PackageInfo").path)
                || fm.fileExists(atPath: child.appending(path: "Bom").path)
        }
    }
}

private final class PackageInfoXMLDelegate: NSObject, XMLParserDelegate {
    var identifier: String?
    var version: String?
    var installLocation: String?
    var payloadFileCount: Int?
    var payloadKB: Int?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName == "pkg-info" {
            identifier = attributeDict["identifier"]
            version = attributeDict["version"]
            installLocation = attributeDict["install-location"]
        } else if elementName == "payload" {
            payloadFileCount = attributeDict["numberOfFiles"].flatMap(Int.init)
            payloadKB = attributeDict["installKBytes"].flatMap(Int.init)
        }
    }
}
