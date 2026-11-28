import Darwin
import Foundation

public struct PackageComponentInfo: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let identifier: String
    public let version: String?
    public let installLocation: String?
    public let payloadFileCount: Int?
    public let payloadKB: Int?
    public let files: [String]
    public let bomUnavailableReason: String?

    public init(
        identifier: String,
        version: String?,
        installLocation: String?,
        payloadFileCount: Int?,
        payloadKB: Int?,
        files: [String],
        bomUnavailableReason: String? = nil
    ) {
        self.id = "\(identifier)-\(installLocation ?? "")"
        self.identifier = identifier
        self.version = version
        self.installLocation = installLocation
        self.payloadFileCount = payloadFileCount
        self.payloadKB = payloadKB
        self.files = files
        self.bomUnavailableReason = bomUnavailableReason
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
    private static let maxMetadataReadBytes = 2 * 1024 * 1024
    private static let maxBomCopyBytes = 64 * 1024 * 1024

    public static func isValidReceiptID(_ id: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_@+"))
        return !id.isEmpty
            && !id.hasPrefix("-")
            && id.count <= 255
            && id.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
    }

    struct ScannedComponent: Sendable {
        let name: String
        let info: ParsedPackageInfo?
        let verifiedBomURL: URL?
        let bomUnavailableReason: String?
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
        let bomCopiesDir = stagingRoot.appending(path: "boms", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }
        try FileManager.default.createDirectory(at: bomCopiesDir, withIntermediateDirectories: false)

        // pkgutil --expand reads only package metadata and Bom archives without running scripts or extracting payloads.
        _ = try await MacUtilityCommand.run(pkgutil, arguments: ["--expand", standardized.path, expandedDir.path])

        let scanned = await Task.detached(priority: .userInitiated) {
            scanExpandedComponents(stagingRoot: stagingRoot, expandedSubdirName: "expanded", bomCopiesDir: bomCopiesDir)
        }.value

        let components = try await buildComponents(from: scanned) { bomURL in
            try await MacUtilityCommand.run(lsbom, arguments: ["-s", bomURL.path])
        }

        return PackageFileInspection(url: standardized, components: components)
    }

    static func buildComponents(
        from scanned: [ScannedComponent],
        runLsbom: @Sendable (URL) async throws -> Data
    ) async throws -> [PackageComponentInfo] {
        var components: [PackageComponentInfo] = []
        for item in scanned {
            var files: [String] = []
            var unavailableReason = item.bomUnavailableReason
            if let bomURL = item.verifiedBomURL {
                do {
                    let bomData = try await runLsbom(bomURL)
                    files = parseLsbomOutput(String(decoding: bomData, as: UTF8.self))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    unavailableReason = coreLocalized("File list unavailable: \(error.localizedDescription)")
                }
            }
            let identifier = item.info?.identifier ?? item.name
            components.append(PackageComponentInfo(
                identifier: identifier,
                version: item.info?.version,
                installLocation: item.info?.installLocation,
                payloadFileCount: item.info?.payloadFileCount,
                payloadKB: item.info?.payloadKB,
                files: files,
                bomUnavailableReason: unavailableReason
            ))
        }
        return components.sorted {
            $0.identifier.localizedStandardCompare($1.identifier) == .orderedAscending
        }
    }

    @MainActor
    public static func listInstalledReceipts() async throws -> [String] {
        let data = try await MacUtilityCommand.run(pkgutil, arguments: ["--pkgs"])
        return splitLinesPreservingSpaces(String(decoding: data, as: UTF8.self))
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
        splitLinesPreservingSpaces(output)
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
        let files = splitLinesPreservingSpaces(filesOutput).filter { !$0.isEmpty }

        return InstalledReceiptDetails(
            packageID: packageID,
            version: version,
            volume: volume,
            installLocation: location,
            installDate: date,
            files: files
        )
    }

    private static func splitLinesPreservingSpaces(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { raw in
            if raw.last == "\r" {
                return String(raw.dropLast())
            }
            return String(raw)
        }
    }

    static func scanExpandedComponents(
        stagingRoot: URL,
        expandedSubdirName: String = "expanded",
        bomCopiesDir: URL,
        maxBomBytes: Int = maxBomCopyBytes
    ) -> [ScannedComponent] {
        let stagingFD = open(stagingRoot.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stagingFD >= 0 else { return [] }
        defer { close(stagingFD) }

        let rootFD = openat(stagingFD, expandedSubdirName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return [] }

        func inspectComponent(dirFD: Int32, name: String) -> ScannedComponent? {
            let infoData = readRegularChild(named: "PackageInfo", in: dirFD, maxBytes: maxMetadataReadBytes)
            let parsedInfo = infoData.flatMap(parsePackageInfoXML)

            var privateBomURL: URL?
            var bomUnavailableReason: String?
            var bomIsRegular = false
            var bomStat = stat()
            if fstatat(dirFD, "Bom", &bomStat, AT_SYMLINK_NOFOLLOW) == 0 {
                bomIsRegular = (bomStat.st_mode & S_IFMT) == S_IFREG
                if let bomData = readRegularChild(named: "Bom", in: dirFD, maxBytes: maxBomBytes) {
                    let copyURL = bomCopiesDir.appending(path: "bom-\(UUID().uuidString)", directoryHint: .notDirectory)
                    if (try? bomData.write(to: copyURL, options: .withoutOverwriting)) != nil {
                        privateBomURL = copyURL
                    } else {
                        bomUnavailableReason = coreLocalized("File list unavailable: could not stage BOM for inspection.")
                    }
                } else {
                    bomUnavailableReason = coreLocalized(
                        "File list unavailable: BOM is unreadable, not a regular file, or exceeds the size limit."
                    )
                }
            } else if errno != ENOENT {
                bomUnavailableReason = coreLocalized("File list unavailable: could not inspect BOM.")
            }

            let hasRegularUnavailableBom = bomIsRegular && bomUnavailableReason != nil
            guard parsedInfo != nil || privateBomURL != nil || hasRegularUnavailableBom else { return nil }
            return ScannedComponent(
                name: name,
                info: parsedInfo,
                verifiedBomURL: privateBomURL,
                bomUnavailableReason: bomUnavailableReason
            )
        }

        if let flat = inspectComponent(dirFD: rootFD, name: expandedSubdirName) {
            close(rootFD)
            return [flat]
        }

        guard let dir = fdopendir(rootFD) else {
            close(rootFD)
            return []
        }
        defer { closedir(dir) }

        var results: [ScannedComponent] = []
        while let entryPtr = readdir(dir) {
            var entry = entryPtr.pointee
            let name = withUnsafePointer(to: &entry.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }

            let childFD = openat(rootFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard childFD >= 0 else { continue }
            defer { close(childFD) }

            if let component = inspectComponent(dirFD: childFD, name: name) {
                results.append(component)
            }
        }
        return results
    }

    private static func readRegularChild(named name: String, in dirFD: Int32, maxBytes: Int) -> Data? {
        let fd = openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size <= maxBytes
        else { return nil }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                if data.count + count > maxBytes { return nil }
                data.append(buffer, count: count)
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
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
