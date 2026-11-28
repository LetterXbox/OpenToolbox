import Darwin
import Foundation

public struct ExtendedAttributeItem: Equatable, Hashable, Identifiable, Sendable {
    public let name: String
    public let data: Data
    public let preview: String

    public var id: String { name }
    public var byteCount: Int { data.count }

    public init(name: String, data: Data, preview: String) {
        self.name = name
        self.data = data
        self.preview = preview
    }
}

public struct FileBSDFlags: Equatable, Hashable, Sendable {
    public let isHidden: Bool
    public let isImmutable: Bool
    public let rawFlags: UInt32

    public init(rawFlags: UInt32) {
        self.rawFlags = rawFlags
        self.isHidden = (rawFlags & UInt32(UF_HIDDEN)) != 0
        self.isImmutable = (rawFlags & UInt32(UF_IMMUTABLE)) != 0
    }
}

public struct SpotlightAttributeEntry: Equatable, Hashable, Identifiable, Sendable {
    public let key: String
    public let value: String

    public var id: String { key }

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

public struct FileMetadataInspection: Equatable, Sendable {
    public let url: URL
    public let isDirectory: Bool
    public let attributes: [ExtendedAttributeItem]
    public let flags: FileBSDFlags
    fileprivate let identity: FileIdentity

    init(
        url: URL,
        isDirectory: Bool,
        attributes: [ExtendedAttributeItem],
        flags: FileBSDFlags,
        identity: FileIdentity
    ) {
        self.url = url
        self.isDirectory = isDirectory
        self.attributes = attributes
        self.flags = flags
        self.identity = identity
    }
}

public struct CleanupFileCandidate: Equatable, Hashable, Identifiable, Sendable {
    public let url: URL
    public let relativePath: String
    public let kind: CleanupFileKind
    public let sizeBytes: Int64
    fileprivate let identity: FileIdentity

    public var id: URL { url }
}

public enum CleanupFileKind: String, Equatable, Hashable, Sendable {
    case dsStore
    case appleDouble
}

public struct FolderCleanupScan: Equatable, Sendable {
    public let rootURL: URL
    public let dsStoreFiles: [CleanupFileCandidate]
    public let appleDoubleFiles: [CleanupFileCandidate]
    public let skippedEntries: Int

    public var totalCount: Int { dsStoreFiles.count + appleDoubleFiles.count }
}

public enum FileMetadataError: Error, Equatable, LocalizedError {
    case protectedDirectory(String)
    case notADirectory(String)
    case symlinkRefused(String)
    case attributeChanged(String)

    public var errorDescription: String? {
        switch self {
        case .protectedDirectory(let path):
            coreLocalized("“\(path)” is a protected system or root folder and cannot be cleaned here.")
        case .notADirectory(let path):
            coreLocalized("“\(path)” is not a folder.")
        case .symlinkRefused(let path):
            coreLocalized("“\(path)” is a symbolic link and was skipped for safety.")
        case .attributeChanged(let name):
            coreLocalized("“\(name)” changed on disk since it was inspected. Refresh and try again.")
        }
    }
}

public enum FileMetadataTool {
    private static let mdls = "/usr/bin/mdls"
    private static let dotClean = "/usr/sbin/dot_clean"

    public static func inspect(at url: URL) throws -> FileMetadataInspection {
        let standardized = url.standardizedFileURL
        return try withOpenNode(at: standardized) { fd, info, identity in
            let isDir = (info.st_mode & S_IFMT) == S_IFDIR
            let names = try listAttributeNames(fd: fd, url: standardized)
            let items = try names.sorted().compactMap { name -> ExtendedAttributeItem? in
                guard let data = try readAttributeValue(fd: fd, name: name, url: standardized) else { return nil }
                return ExtendedAttributeItem(name: name, data: data, preview: formatAttributePreview(data))
            }
            return FileMetadataInspection(
                url: standardized,
                isDirectory: isDir,
                attributes: items,
                flags: FileBSDFlags(rawFlags: info.st_flags),
                identity: identity
            )
        }
    }

    public static func removeAttribute(
        named name: String,
        matching inspection: FileMetadataInspection
    ) throws {
        guard let expected = inspection.attributes.first(where: { $0.name == name }) else {
            throw FileMetadataError.attributeChanged(name)
        }
        try withOpenNode(at: inspection.url) { fd, _, identity in
            guard identity == inspection.identity,
                  let liveData = try readAttributeValue(fd: fd, name: name, url: inspection.url),
                  liveData == expected.data
            else {
                throw FileMetadataError.attributeChanged(name)
            }
            if fremovexattr(fd, name, 0) != 0 {
                let code = errno
                if code == ENOATTR { throw FileMetadataError.attributeChanged(name) }
                throw posixError(code, url: inspection.url)
            }
        }
    }

    public static func setHidden(_ hidden: Bool, matching inspection: FileMetadataInspection) throws -> FileBSDFlags {
        try updateFlag(UInt32(UF_HIDDEN), enabled: hidden, matching: inspection)
    }

    public static func setImmutable(_ immutable: Bool, matching inspection: FileMetadataInspection) throws -> FileBSDFlags {
        try updateFlag(UInt32(UF_IMMUTABLE), enabled: immutable, matching: inspection)
    }

    private static func updateFlag(
        _ bit: UInt32,
        enabled: Bool,
        matching inspection: FileMetadataInspection
    ) throws -> FileBSDFlags {
        try withOpenNode(at: inspection.url) { fd, info, identity in
            guard identity == inspection.identity else {
                throw FileToolError.changed(inspection.url)
            }
            let updated = enabled ? (info.st_flags | bit) : (info.st_flags & ~bit)
            guard fchflags(fd, updated) == 0 else {
                throw posixError(errno, url: inspection.url)
            }
            return FileBSDFlags(rawFlags: updated)
        }
    }

    @MainActor
    public static func readSpotlightMetadata(at url: URL) async throws -> [SpotlightAttributeEntry] {
        let standardized = url.standardizedFileURL
        let data = try await MacUtilityCommand.run(mdls, arguments: ["-plist", "-", standardized.path])
        return parseSpotlightPlist(data)
    }

    public static func parseSpotlightPlist(_ data: Data) -> [SpotlightAttributeEntry] {
        guard let raw = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = raw as? [String: Any]
        else { return [] }

        return dict.keys.sorted().map { key in
            SpotlightAttributeEntry(key: key, value: describeValue(dict[key]))
        }
    }

    public static func validateCleanupRoot(_ url: URL, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> URL {
        let standardized = url.standardizedFileURL
        var info = stat()
        guard lstat(standardized.path, &info) == 0 else {
            throw posixError(errno, url: standardized)
        }
        let fileType = info.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw FileMetadataError.symlinkRefused(standardized.path)
        }
        guard fileType == S_IFDIR else {
            throw FileMetadataError.notADirectory(standardized.path)
        }

        let resolvedPath = standardized.resolvingSymlinksInPath().path
        let homePath = homeDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let protectedExact: Set<String> = [
            "/", "/System", "/Library", "/Applications", "/Users", "/Volumes",
            "/bin", "/sbin", "/usr", "/etc", "/var", "/private", "/dev", homePath,
        ]
        if protectedExact.contains(resolvedPath) || resolvedPath.hasPrefix("/System/") {
            throw FileMetadataError.protectedDirectory(resolvedPath)
        }
        return standardized
    }

    public static func scanCleanupFolder(at url: URL) throws -> FolderCleanupScan {
        let root = try validateCleanupRoot(url)

        var dsStore: [CleanupFileCandidate] = []
        var appleDouble: [CleanupFileCandidate] = []
        var skipped = 0

        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else {
            throw posixError(errno, url: root)
        }

        // POSIX readdir reports AppleDouble (._*) files that FileManager.enumerator may hide on APFS.
        func walk(dirFD: Int32, dirURL: URL, relativePrefix: String) {
            guard let dir = fdopendir(dirFD) else {
                close(dirFD)
                skipped += 1
                return
            }
            defer { closedir(dir) }

            while let entryPtr = readdir(dir) {
                var entry = entryPtr.pointee
                let name = withUnsafePointer(to: &entry.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                        String(cString: $0)
                    }
                }
                if name == "." || name == ".." { continue }

                var st = stat()
                guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                    skipped += 1
                    continue
                }

                let fileType = st.st_mode & S_IFMT
                if fileType == S_IFLNK { continue }

                let childURL = dirURL.appending(path: name, directoryHint: fileType == S_IFDIR ? .isDirectory : .notDirectory)
                let relative = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"

                if fileType == S_IFDIR {
                    let childFD = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    if childFD >= 0 {
                        walk(dirFD: childFD, dirURL: childURL, relativePrefix: relative)
                    } else {
                        skipped += 1
                    }
                    continue
                }

                guard fileType == S_IFREG else { continue }
                guard name == ".DS_Store" || (name.hasPrefix("._") && name.count > 2) else { continue }

                let kind: CleanupFileKind = name == ".DS_Store" ? .dsStore : .appleDouble
                let candidate = CleanupFileCandidate(
                    url: childURL.standardizedFileURL,
                    relativePath: relative,
                    kind: kind,
                    sizeBytes: st.st_size,
                    identity: FileIdentity(st)
                )
                if kind == .dsStore {
                    dsStore.append(candidate)
                } else {
                    appleDouble.append(candidate)
                }
            }
        }

        walk(dirFD: rootFD, dirURL: root, relativePrefix: "")

        return FolderCleanupScan(
            rootURL: root,
            dsStoreFiles: dsStore.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending },
            appleDoubleFiles: appleDouble.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending },
            skippedEntries: skipped
        )
    }

    @MainActor
    public static func runDotClean(at url: URL) async throws {
        let root = try validateCleanupRoot(url)
        _ = try await MacUtilityCommand.run(dotClean, arguments: ["-m", root.path])
    }

    public static func removeDSStoreFiles(from scan: FolderCleanupScan) -> (removed: Int, failed: Int) {
        var removed = 0
        var failed = 0
        for item in scan.dsStoreFiles where item.url.lastPathComponent == ".DS_Store" {
            let parent = item.url.deletingLastPathComponent()
            let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard parentFD >= 0 else {
                failed += 1
                continue
            }
            defer { close(parentFD) }

            var st = stat()
            guard fstatat(parentFD, ".DS_Store", &st, AT_SYMLINK_NOFOLLOW) == 0,
                  (st.st_mode & S_IFMT) == S_IFREG,
                  FileIdentity(st) == item.identity
            else {
                failed += 1
                continue
            }
            if unlinkat(parentFD, ".DS_Store", 0) == 0 {
                removed += 1
            } else {
                failed += 1
            }
        }
        return (removed, failed)
    }

    public static func formatAttributePreview(_ data: Data) -> String {
        if data.isEmpty { return "" }
        if data.starts(with: Data("bplist00".utf8)) || data.starts(with: Data("<?xml".utf8)),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        {
            return describeValue(plist)
        }
        if let text = String(data: data, encoding: .utf8),
           text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\t" })
        {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count > 240 {
                return String(trimmed.prefix(240)) + "…"
            }
            return trimmed
        }
        let sample = data.prefix(32).map { String(format: "%02x", $0) }.joined(separator: " ")
        return data.count > 32 ? "\(sample) …" : sample
    }

    private static func describeValue(_ value: Any?) -> String {
        switch value {
        case let flag as Bool:
            return flag ? "true" : "false"
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        case let date as Date:
            return ISO8601DateFormatter().string(from: date)
        case let text as String:
            return text
        case let array as [Any]:
            return array.map { describeValue($0) }.joined(separator: ", ")
        case let dict as [String: Any]:
            return dict.keys.sorted().map { "\($0): \(describeValue(dict[$0]))" }.joined(separator: "; ")
        case let data as Data:
            return "\(data.count) bytes"
        default:
            return String(describing: value ?? "")
        }
    }

    private static func withOpenNode<T>(
        at url: URL,
        _ operation: (Int32, stat, FileIdentity) throws -> T
    ) throws -> T {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw posixError(EINVAL, url: url) }
            let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {
                if errno == ELOOP { throw FileMetadataError.symlinkRefused(url.path) }
                throw posixError(errno, url: url)
            }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw posixError(errno, url: url) }
            return try operation(fd, info, FileIdentity(info))
        }
    }

    private static func listAttributeNames(fd: Int32, url: URL) throws -> [String] {
        let length = flistxattr(fd, nil, 0, 0)
        if length < 0 {
            throw posixError(errno, url: url)
        }
        guard length > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: length)
        let readCount = buffer.withUnsafeMutableBytes { raw in
            flistxattr(fd, raw.baseAddress?.assumingMemoryBound(to: CChar.self), raw.count, 0)
        }
        guard readCount >= 0 else {
            throw posixError(errno, url: url)
        }
        return buffer.prefix(readCount)
            .split(separator: 0)
            .map { String(decoding: $0, as: UTF8.self) }
            .filter { !$0.isEmpty }
    }

    private static func readAttributeValue(fd: Int32, name: String, url: URL) throws -> Data? {
        let length = fgetxattr(fd, name, nil, 0, 0, 0)
        if length < 0 {
            if errno == ENOATTR { return nil }
            throw posixError(errno, url: url)
        }
        if length == 0 { return Data() }
        var data = Data(count: length)
        let readCount = data.withUnsafeMutableBytes { raw in
            fgetxattr(fd, name, raw.baseAddress, raw.count, 0, 0)
        }
        if readCount < 0 {
            if errno == ENOATTR { return nil }
            throw posixError(errno, url: url)
        }
        data.count = readCount
        return data
    }

    private static func posixError(_ code: Int32, url: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
    }
}
