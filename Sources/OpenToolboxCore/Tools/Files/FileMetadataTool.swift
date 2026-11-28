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
    fileprivate let relativeComponents: [String]
    fileprivate let identity: FileIdentity
    fileprivate let companionIdentity: FileIdentity?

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
    fileprivate let rootIdentity: FileIdentity

    public var totalCount: Int { dsStoreFiles.count + appleDoubleFiles.count }
}

public struct CleanupActionOutcome: Equatable, Sendable {
    public let cleaned: Int
    public let skipped: Int
    public let warnings: [String]

    public init(cleaned: Int, skipped: Int, warnings: [String] = []) {
        self.cleaned = cleaned
        self.skipped = skipped
        self.warnings = warnings
    }
}

public enum FileMetadataError: Error, Equatable, LocalizedError {
    case protectedDirectory(String)
    case notADirectory(String)
    case symlinkRefused(String)
    case attributeChanged(String)
    case rootFolderChanged(String)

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
        case .rootFolderChanged(let path):
            coreLocalized("“\(path)” changed since it was scanned. Rescan and try again.")
        }
    }
}

public enum FileMetadataTool {
    private static let mdls = "/usr/bin/mdls"
    private static let maxAppleDoubleReadBytes = 16 * 1024 * 1024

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

    public static func validateCleanupRoot(
        _ url: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> URL {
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

    static func validAppleDoubleCompanionName(for sidecarName: String) -> String? {
        guard sidecarName.hasPrefix("._"), sidecarName.count > 2 else { return nil }
        let companion = String(sidecarName.dropFirst(2))
        guard !companion.isEmpty, companion != ".", companion != "..", !companion.contains("/") else {
            return nil
        }
        return companion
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
        var rootStat = stat()
        guard fstat(rootFD, &rootStat) == 0 else {
            let code = errno
            close(rootFD)
            throw posixError(code, url: root)
        }
        let rootIdentity = FileIdentity(rootStat)

        // POSIX readdir reports AppleDouble (._*) files that FileManager.enumerator may hide on APFS.
        func walk(dirFD: Int32, dirURL: URL, components: [String]) {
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

                let childComponents = components + [name]
                let childURL = dirURL.appending(path: name, directoryHint: fileType == S_IFDIR ? .isDirectory : .notDirectory)

                if fileType == S_IFDIR {
                    let childFD = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    if childFD >= 0 {
                        walk(dirFD: childFD, dirURL: childURL, components: childComponents)
                    } else {
                        skipped += 1
                    }
                    continue
                }

                guard fileType == S_IFREG else { continue }

                if name == ".DS_Store" {
                    dsStore.append(CleanupFileCandidate(
                        url: childURL.standardizedFileURL,
                        relativePath: childComponents.joined(separator: "/"),
                        kind: .dsStore,
                        sizeBytes: st.st_size,
                        relativeComponents: childComponents,
                        identity: FileIdentity(st),
                        companionIdentity: nil
                    ))
                } else if let companionName = validAppleDoubleCompanionName(for: name) {
                    var compStat = stat()
                    var compIdentity: FileIdentity?
                    if fstatat(dirFD, companionName, &compStat, AT_SYMLINK_NOFOLLOW) == 0 {
                        let compType = compStat.st_mode & S_IFMT
                        if compType == S_IFREG || compType == S_IFDIR {
                            compIdentity = FileIdentity(compStat)
                        }
                    }
                    appleDouble.append(CleanupFileCandidate(
                        url: childURL.standardizedFileURL,
                        relativePath: childComponents.joined(separator: "/"),
                        kind: .appleDouble,
                        sizeBytes: st.st_size,
                        relativeComponents: childComponents,
                        identity: FileIdentity(st),
                        companionIdentity: compIdentity
                    ))
                }
            }
        }

        walk(dirFD: rootFD, dirURL: root, components: [])

        return FolderCleanupScan(
            rootURL: root,
            dsStoreFiles: dsStore.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending },
            appleDoubleFiles: appleDouble.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending },
            skippedEntries: skipped,
            rootIdentity: rootIdentity
        )
    }

    struct AppleDoubleMergeHooks {
        var beforeCommit: ((URL) -> Void)?
        var onVerifyChunkRead: (() -> Void)?
        var writeAttribute: (Int32, String, Data) -> Int32
        var unlinkStaged: (Int32, String) -> Int32

        init(
            beforeCommit: ((URL) -> Void)? = nil,
            onVerifyChunkRead: (() -> Void)? = nil,
            writeAttribute: @escaping (Int32, String, Data) -> Int32 = { fd, name, data in
                data.withUnsafeBytes {
                    fsetxattr(fd, name, $0.baseAddress, $0.count, 0, XATTR_CREATE)
                }
            },
            unlinkStaged: @escaping (Int32, String) -> Int32 = { parentFD, name in
                unlinkat(parentFD, name, 0)
            }
        ) {
            self.beforeCommit = beforeCommit
            self.onVerifyChunkRead = onVerifyChunkRead
            self.writeAttribute = writeAttribute
            self.unlinkStaged = unlinkStaged
        }
    }

    public static func mergeAndCleanAppleDoubleFiles(from scan: FolderCleanupScan) throws -> CleanupActionOutcome {
        try mergeAndCleanAppleDoubleFiles(from: scan, hooks: AppleDoubleMergeHooks())
    }

    static func mergeAndCleanAppleDoubleFiles(
        from scan: FolderCleanupScan,
        hooks: AppleDoubleMergeHooks
    ) throws -> CleanupActionOutcome {
        let rootFD = try openVerifiedRoot(for: scan)
        defer { close(rootFD) }

        var cleaned = 0
        var skipped = 0
        var warnings: [String] = []

        for item in scan.appleDoubleFiles {
            guard let fileName = item.relativeComponents.last,
                  let companionName = validAppleDoubleCompanionName(for: fileName),
                  let expectedCompanion = item.companionIdentity,
                  let parentFD = openAnchoredParent(of: item.relativeComponents, under: rootFD)
            else {
                skipped += 1
                continue
            }
            defer { close(parentFD) }

            let parentURL = item.url.deletingLastPathComponent()
            let outcome = mergeAndRemoveAppleDouble(
                sidecarName: fileName,
                companionName: companionName,
                expectedSidecarIdentity: item.identity,
                expectedCompanionIdentity: expectedCompanion,
                parentFD: parentFD,
                parentURL: parentURL,
                hooks: hooks
            )
            if outcome.cleaned {
                cleaned += 1
            } else {
                skipped += 1
            }
            if let warning = outcome.warning {
                warnings.append(warning)
            }
        }

        return CleanupActionOutcome(cleaned: cleaned, skipped: skipped, warnings: warnings)
    }

    public static func removeDSStoreFiles(from scan: FolderCleanupScan) throws -> CleanupActionOutcome {
        let rootFD = try openVerifiedRoot(for: scan)
        defer { close(rootFD) }

        var cleaned = 0
        var skipped = 0
        var warnings: [String] = []

        for item in scan.dsStoreFiles {
            guard item.relativeComponents.last == ".DS_Store",
                  let parentFD = openAnchoredParent(of: item.relativeComponents, under: rootFD)
            else {
                skipped += 1
                continue
            }
            defer { close(parentFD) }

            let parentURL = item.url.deletingLastPathComponent()
            let outcome = stageVerifyAndUnlink(
                name: ".DS_Store",
                expectedIdentity: item.identity,
                parentFD: parentFD,
                parentURL: parentURL
            )
            if outcome.cleaned {
                cleaned += 1
            } else {
                skipped += 1
            }
            if let warning = outcome.warning {
                warnings.append(warning)
            }
        }

        return CleanupActionOutcome(cleaned: cleaned, skipped: skipped, warnings: warnings)
    }

    private static func openVerifiedRoot(for scan: FolderCleanupScan) throws -> Int32 {
        _ = try validateCleanupRoot(scan.rootURL)
        let fd = open(scan.rootURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            throw posixError(errno, url: scan.rootURL)
        }
        var st = stat()
        guard fstat(fd, &st) == 0, FileIdentity(st) == scan.rootIdentity else {
            close(fd)
            throw FileMetadataError.rootFolderChanged(scan.rootURL.path)
        }
        return fd
    }

    private static func openAnchoredParent(of components: [String], under rootFD: Int32) -> Int32? {
        guard !components.isEmpty else { return nil }
        var currentFD = dup(rootFD)
        guard currentFD >= 0 else { return nil }
        let directoryComponents = components.dropLast()
        for component in directoryComponents {
            guard !component.isEmpty, component != ".", component != ".." else {
                close(currentFD)
                return nil
            }
            let nextFD = openat(currentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(currentFD)
            guard nextFD >= 0 else { return nil }
            currentFD = nextFD
        }
        return currentFD
    }

    private static func stageVerifyAndUnlink(
        name: String,
        expectedIdentity: FileIdentity,
        parentFD: Int32,
        parentURL: URL
    ) -> (cleaned: Bool, warning: String?) {
        var pre = stat()
        guard fstatat(parentFD, name, &pre, AT_SYMLINK_NOFOLLOW) == 0,
              (pre.st_mode & S_IFMT) == S_IFREG,
              FileIdentity(pre) == expectedIdentity
        else { return (false, nil) }

        let staged = ".opentoolbox-clean-\(UUID().uuidString)"
        guard renameatx_np(parentFD, name, parentFD, staged, UInt32(RENAME_EXCL)) == 0 else {
            return (false, nil)
        }

        func restore() -> (Bool, String?) {
            if renameatx_np(parentFD, staged, parentFD, name, UInt32(RENAME_EXCL)) == 0 {
                return (false, nil)
            }
            let recoveryPath = parentURL.appending(path: staged).path
            return (
                false,
                coreLocalized("Could not restore “\(name)” because another file replaced it; kept at \(recoveryPath).")
            )
        }

        var moved = stat()
        guard fstatat(parentFD, staged, &moved, AT_SYMLINK_NOFOLLOW) == 0,
              (moved.st_mode & S_IFMT) == S_IFREG,
              FileIdentity(moved) == expectedIdentity
        else {
            return restore()
        }

        if unlinkat(parentFD, staged, 0) == 0 {
            return (true, nil)
        }
        return restore()
    }

    private static func mergeAndRemoveAppleDouble(
        sidecarName: String,
        companionName: String,
        expectedSidecarIdentity: FileIdentity,
        expectedCompanionIdentity: FileIdentity,
        parentFD: Int32,
        parentURL: URL,
        hooks: AppleDoubleMergeHooks
    ) -> (cleaned: Bool, warning: String?) {
        var pre = stat()
        guard fstatat(parentFD, sidecarName, &pre, AT_SYMLINK_NOFOLLOW) == 0,
              (pre.st_mode & S_IFMT) == S_IFREG,
              FileIdentity(pre) == expectedSidecarIdentity
        else { return (false, nil) }

        let companionFD = openat(parentFD, companionName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard companionFD >= 0 else { return (false, nil) }
        defer { close(companionFD) }

        var compStat = stat()
        guard fstat(companionFD, &compStat) == 0,
              ((compStat.st_mode & S_IFMT) == S_IFREG || (compStat.st_mode & S_IFMT) == S_IFDIR),
              FileIdentity(compStat) == expectedCompanionIdentity
        else { return (false, nil) }

        let staged = ".opentoolbox-ad-\(UUID().uuidString)"
        guard renameatx_np(parentFD, sidecarName, parentFD, staged, UInt32(RENAME_EXCL)) == 0 else {
            return (false, nil)
        }

        func restore(extraWarning: String? = nil) -> (Bool, String?) {
            if renameatx_np(parentFD, staged, parentFD, sidecarName, UInt32(RENAME_EXCL)) == 0 {
                return (false, extraWarning)
            }
            let recoveryPath = parentURL.appending(path: staged).path
            let restoreNote = coreLocalized(
                "Could not restore “\(sidecarName)” because another file replaced it; kept at \(recoveryPath)."
            )
            let combined = extraWarning.map { "\($0) \(restoreNote)" } ?? restoreNote
            return (false, combined)
        }

        let sidecarFD = openat(parentFD, staged, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard sidecarFD >= 0 else { return restore() }
        defer { close(sidecarFD) }

        var moved = stat()
        guard fstat(sidecarFD, &moved) == 0,
              (moved.st_mode & S_IFMT) == S_IFREG,
              FileIdentity(moved) == expectedSidecarIdentity,
              moved.st_size <= maxAppleDoubleReadBytes,
              let sidecarData = readRegularFD(sidecarFD, maxBytes: maxAppleDoubleReadBytes)
        else {
            return restore()
        }

        guard let parsed = parseAppleDouble(sidecarData) else {
            return restore()
        }

        var attributesToApply: [(name: String, data: Data)] = []
        if let finderInfo = parsed.finderInfo {
            attributesToApply.append(("com.apple.FinderInfo", finderInfo))
        }
        if let resourceFork = parsed.resourceFork {
            attributesToApply.append(("com.apple.ResourceFork", resourceFork))
        }
        for (name, data) in parsed.extendedAttributes {
            attributesToApply.append((name, data))
        }

        let companionURL = parentURL.appending(path: companionName)
        var pendingWrites: [(name: String, data: Data)] = []
        for (attrName, attrData) in attributesToApply {
            do {
                if let existing = try readAttributeValue(fd: companionFD, name: attrName, url: companionURL) {
                    if existing != attrData {
                        return restore()
                    }
                } else {
                    pendingWrites.append((attrName, attrData))
                }
            } catch {
                return restore()
            }
        }

        var writtenNames: [String] = []
        for (attrName, attrData) in pendingWrites {
            let rc = hooks.writeAttribute(companionFD, attrName, attrData)
            if rc != 0 {
                return restore(
                    extraWarning: partialWriteWarning(companionName: companionName, writtenNames: writtenNames)
                )
            }
            writtenNames.append(attrName)
        }

        hooks.beforeCommit?(companionURL)

        guard lseek(sidecarFD, 0, SEEK_SET) == 0,
              readRegularFD(
                  sidecarFD,
                  maxBytes: maxAppleDoubleReadBytes,
                  onChunkRead: hooks.onVerifyChunkRead
              ) == sidecarData
        else {
            return restore(
                extraWarning: partialWriteWarning(companionName: companionName, writtenNames: writtenNames)
            )
        }

        var postSidecarStat = stat()
        var stagedEntryStat = stat()
        var postCompStat = stat()
        guard fstat(sidecarFD, &postSidecarStat) == 0,
              (postSidecarStat.st_mode & S_IFMT) == S_IFREG,
              FileIdentity(postSidecarStat) == expectedSidecarIdentity,
              postSidecarStat.st_size == moved.st_size,
              postSidecarStat.st_mtimespec.tv_sec == moved.st_mtimespec.tv_sec,
              postSidecarStat.st_mtimespec.tv_nsec == moved.st_mtimespec.tv_nsec,
              postSidecarStat.st_ctimespec.tv_sec == moved.st_ctimespec.tv_sec,
              postSidecarStat.st_ctimespec.tv_nsec == moved.st_ctimespec.tv_nsec,
              fstatat(parentFD, staged, &stagedEntryStat, AT_SYMLINK_NOFOLLOW) == 0,
              (stagedEntryStat.st_mode & S_IFMT) == S_IFREG,
              FileIdentity(stagedEntryStat) == expectedSidecarIdentity,
              fstatat(parentFD, companionName, &postCompStat, AT_SYMLINK_NOFOLLOW) == 0,
              ((postCompStat.st_mode & S_IFMT) == S_IFREG || (postCompStat.st_mode & S_IFMT) == S_IFDIR),
              FileIdentity(postCompStat) == expectedCompanionIdentity
        else {
            return restore(
                extraWarning: partialWriteWarning(companionName: companionName, writtenNames: writtenNames)
            )
        }

        if hooks.unlinkStaged(parentFD, staged) == 0 {
            return (true, nil)
        }
        return restore(
            extraWarning: partialWriteWarning(companionName: companionName, writtenNames: writtenNames)
        )
    }

    private static func partialWriteWarning(companionName: String, writtenNames: [String]) -> String? {
        guard !writtenNames.isEmpty else { return nil }
        let added = writtenNames.joined(separator: ", ")
        return coreLocalized(
            "Kept sidecar after incomplete merge on “\(companionName)”; already added: \(added)."
        )
    }

    struct ParsedAppleDouble: Equatable, Sendable {
        let finderInfo: Data?
        let resourceFork: Data?
        let extendedAttributes: [(String, Data)]

        static func == (lhs: ParsedAppleDouble, rhs: ParsedAppleDouble) -> Bool {
            lhs.finderInfo == rhs.finderInfo
                && lhs.resourceFork == rhs.resourceFork
                && lhs.extendedAttributes.count == rhs.extendedAttributes.count
                && zip(lhs.extendedAttributes, rhs.extendedAttributes).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        }
    }

    static func parseAppleDouble(_ data: Data) -> ParsedAppleDouble? {
        guard data.count >= 26, data.count <= maxAppleDoubleReadBytes else { return nil }
        let magic = readUInt32BE(data, at: 0)
        let version = readUInt32BE(data, at: 4)
        guard magic == 0x0005_1607, version == 0x0002_0000 else { return nil }

        let entryCount = Int(readUInt16BE(data, at: 24))
        let tableEnd = 26 + entryCount * 12
        guard entryCount > 0, tableEnd <= data.count else { return nil }

        struct EntryDescriptor {
            let entryID: UInt32
            let offset: Int
            let length: Int
        }

        var seenEntryIDs: Set<UInt32> = []
        var descriptors: [EntryDescriptor] = []
        var nonEmptyRanges: [Range<Int>] = []

        for index in 0..<entryCount {
            let base = 26 + index * 12
            let entryID = readUInt32BE(data, at: base)
            let offset = Int(readUInt32BE(data, at: base + 4))
            let length = Int(readUInt32BE(data, at: base + 8))
            guard seenEntryIDs.insert(entryID).inserted else { return nil }
            guard offset >= 0,
                  length >= 0,
                  offset <= data.count,
                  length <= data.count - offset
            else { return nil }
            if length > 0 {
                guard offset >= tableEnd else { return nil }
                nonEmptyRanges.append(offset..<(offset + length))
            }
            descriptors.append(EntryDescriptor(entryID: entryID, offset: offset, length: length))
        }

        let sortedRanges = nonEmptyRanges.sorted { $0.lowerBound < $1.lowerBound }
        for (previous, current) in zip(sortedRanges, sortedRanges.dropFirst()) {
            guard previous.upperBound <= current.lowerBound else { return nil }
        }

        var finderInfo: Data?
        var resourceFork: Data?
        var attrs: [(String, Data)] = []
        var seenAttrNames: Set<String> = []
        var remainingByteBudget = maxAppleDoubleReadBytes

        for descriptor in descriptors {
            let offset = descriptor.offset
            let length = descriptor.length
            let slice = data[offset..<(offset + length)]

            switch descriptor.entryID {
            case 2:
                if length > 0 {
                    guard length <= remainingByteBudget else { return nil }
                    remainingByteBudget -= length
                    resourceFork = Data(slice)
                }
            case 9:
                guard length == 0 || length >= 32 else { return nil }
                if length >= 32 {
                    let info = Data(slice.prefix(32))
                    if info.contains(where: { $0 != 0 }) {
                        guard 32 <= remainingByteBudget else { return nil }
                        remainingByteBudget -= 32
                        finderInfo = info
                    }
                    if length > 32 {
                        let trailing = slice.dropFirst(32)
                        if trailing.contains(where: { $0 != 0 }) {
                            guard length >= 34 + 36 else { return nil }
                            let padBytes = data[(offset + 32)..<(offset + 34)]
                            guard padBytes.allSatisfy({ $0 == 0 }) else { return nil }
                            let attrHeaderOffset = offset + 34
                            guard readUInt32BE(data, at: attrHeaderOffset) == 0x4154_5452,
                                  let parsedAttrs = parseEmbeddedAttrBlock(
                                      data,
                                      headerOffset: attrHeaderOffset,
                                      entryEnd: offset + length,
                                      maxTotalBytes: remainingByteBudget
                                  )
                            else { return nil }
                            for (name, value) in parsedAttrs {
                                guard seenAttrNames.insert(name).inserted,
                                      value.count <= remainingByteBudget
                                else { return nil }
                                remainingByteBudget -= value.count
                                attrs.append((name, value))
                            }
                        }
                    }
                }
            default:
                if length > 0 {
                    return nil
                }
            }
        }

        if finderInfo != nil, seenAttrNames.contains("com.apple.FinderInfo") {
            return nil
        }
        if resourceFork != nil, seenAttrNames.contains("com.apple.ResourceFork") {
            return nil
        }

        guard finderInfo != nil || resourceFork != nil || !attrs.isEmpty else {
            return nil
        }

        return ParsedAppleDouble(finderInfo: finderInfo, resourceFork: resourceFork, extendedAttributes: attrs)
    }

    private static func parseEmbeddedAttrBlock(
        _ data: Data,
        headerOffset: Int,
        entryEnd: Int,
        maxTotalBytes: Int
    ) -> [(String, Data)]? {
        guard headerOffset + 36 <= entryEnd else { return nil }
        let totalSize = Int(readUInt32BE(data, at: headerOffset + 8))
        let dataStart = Int(readUInt32BE(data, at: headerOffset + 12))
        let dataLength = Int(readUInt32BE(data, at: headerOffset + 16))
        guard totalSize >= headerOffset + 36,
              totalSize <= entryEnd,
              dataStart >= headerOffset + 36,
              dataStart <= totalSize,
              dataLength >= 0,
              dataLength <= totalSize - dataStart
        else { return nil }
        if totalSize < entryEnd {
            guard data[totalSize..<entryEnd].allSatisfy({ $0 == 0 }) else { return nil }
        }
        let dataEnd = dataStart + dataLength
        let numAttrs = Int(readUInt16BE(data, at: headerOffset + 34))
        var cursor = headerOffset + 36

        struct AttrSpec {
            let name: String
            let offset: Int
            let length: Int
        }

        var specs: [AttrSpec] = []
        var seenNames: Set<String> = []
        var nonEmptyRanges: [Range<Int>] = []
        var totalDecodedBytes = 0

        for _ in 0..<numAttrs {
            guard cursor + 11 <= dataStart else { return nil }
            let attrOffset = Int(readUInt32BE(data, at: cursor))
            let attrLength = Int(readUInt32BE(data, at: cursor + 4))
            let nameLen = Int(data[cursor + 10])
            let nameStart = cursor + 11
            guard nameLen > 0, nameLen <= dataStart - nameStart else { return nil }

            let rawName = data[nameStart..<(nameStart + nameLen)]
            guard rawName.last == 0 else { return nil }
            let nameBytes = rawName.dropLast()
            guard !nameBytes.isEmpty,
                  !nameBytes.contains(0),
                  let name = String(bytes: nameBytes, encoding: .utf8),
                  seenNames.insert(name).inserted
            else { return nil }

            guard attrOffset >= dataStart,
                  attrLength >= 0,
                  attrOffset <= dataEnd,
                  attrLength <= dataEnd - attrOffset
            else { return nil }
            if attrLength > 0 {
                nonEmptyRanges.append(attrOffset..<(attrOffset + attrLength))
                guard attrLength <= maxTotalBytes - totalDecodedBytes else { return nil }
                totalDecodedBytes += attrLength
            }

            specs.append(AttrSpec(name: name, offset: attrOffset, length: attrLength))
            let entrySize = 11 + nameLen
            let padded = (entrySize + 3) & ~3
            guard padded <= dataStart - cursor else { return nil }
            cursor += padded
        }

        let sortedRanges = nonEmptyRanges.sorted { $0.lowerBound < $1.lowerBound }
        for (previous, current) in zip(sortedRanges, sortedRanges.dropFirst()) {
            guard previous.upperBound <= current.lowerBound else { return nil }
        }

        return specs.map { spec in
            (spec.name, Data(data[spec.offset..<(spec.offset + spec.length)]))
        }
    }

    private static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16 {
        (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    private static func readRegularFD(
        _ fd: Int32,
        maxBytes: Int,
        onChunkRead: (() -> Void)? = nil
    ) -> Data? {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                if result.count + count > maxBytes { return nil }
                result.append(buffer, count: count)
                onChunkRead?()
            } else if count == 0 {
                return result
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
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

    static func describeValue(_ value: Any?) -> String {
        switch value {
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
