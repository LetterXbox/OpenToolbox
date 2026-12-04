import CryptoKit
import Darwin
import Foundation

public enum LaunchAgentDomain: String, CaseIterable, Equatable, Hashable, Identifiable, Sendable {
    case userAgent
    case systemAgent
    case systemDaemon

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .userAgent: coreLocalized("User Agents")
        case .systemAgent: coreLocalized("System Agents")
        case .systemDaemon: coreLocalized("System Daemons")
        }
    }

    public var isManageableWithoutAdmin: Bool {
        self == .userAgent
    }
}

public struct LaunchAgentEntry: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let domain: LaunchAgentDomain
    public let plistURL: URL
    public let program: String?
    public let arguments: [String]
    public let runAtLoad: Bool
    public let keepAlive: Bool
    public let startIntervalSeconds: Int?
    public let plistDisabled: Bool
    public let launchctlDisabledOverride: Bool?
    public let runningPID: Int32?
    public let lastExitStatus: Int32?
    public let hasDuplicateLabel: Bool
    public let isStatusVerified: Bool
    fileprivate let plistDigest: Data
    fileprivate let fileIdentity: FileIdentity?

    public var isEffectivelyDisabled: Bool {
        launchctlDisabledOverride ?? plistDisabled
    }

    public var canToggle: Bool {
        domain.isManageableWithoutAdmin && isStatusVerified && !hasDuplicateLabel && fileIdentity != nil
    }

    public var commandSummary: String? {
        if !arguments.isEmpty {
            return arguments.joined(separator: " ")
        }
        return program
    }

    init(
        id: String,
        label: String,
        domain: LaunchAgentDomain,
        plistURL: URL,
        program: String?,
        arguments: [String],
        runAtLoad: Bool,
        keepAlive: Bool,
        startIntervalSeconds: Int?,
        plistDisabled: Bool,
        launchctlDisabledOverride: Bool?,
        runningPID: Int32?,
        lastExitStatus: Int32?,
        hasDuplicateLabel: Bool,
        isStatusVerified: Bool = false,
        plistDigest: Data,
        fileIdentity: FileIdentity?
    ) {
        self.id = id
        self.label = label
        self.domain = domain
        self.plistURL = plistURL
        self.program = program
        self.arguments = arguments
        self.runAtLoad = runAtLoad
        self.keepAlive = keepAlive
        self.startIntervalSeconds = startIntervalSeconds
        self.plistDisabled = plistDisabled
        self.launchctlDisabledOverride = launchctlDisabledOverride
        self.runningPID = runningPID
        self.lastExitStatus = lastExitStatus
        self.hasDuplicateLabel = hasDuplicateLabel
        self.isStatusVerified = isStatusVerified
        self.plistDigest = plistDigest
        self.fileIdentity = fileIdentity
    }
}

public struct LaunchctlProcessState: Equatable, Hashable, Sendable {
    public let pid: Int32?
    public let lastExitStatus: Int32?

    public init(pid: Int32?, lastExitStatus: Int32?) {
        self.pid = pid
        self.lastExitStatus = lastExitStatus
    }
}

public enum LaunchAgentToggleOutcome: Equatable, Sendable {
    case completed(String)
    case partial(String)
}

public enum LaunchAgentsError: Error, Equatable, LocalizedError {
    case readOnlyDomain(String)
    case invalidLabel(String)
    case plistNotInUserDomain(String)
    case plistChanged(String)
    case ambiguousLabel(String)
    case symlinkRefused(String)
    case verificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .readOnlyDomain(let label):
            coreLocalized("“\(label)” belongs to a system domain and requires administrator privileges to change.")
        case .invalidLabel(let label):
            coreLocalized("“\(label)” is not a valid launch agent label.")
        case .plistNotInUserDomain(let path):
            coreLocalized("“\(path)” is not inside ~/Library/LaunchAgents.")
        case .plistChanged(let label):
            coreLocalized("“\(label)” changed on disk since it was listed. Refresh and try again.")
        case .ambiguousLabel(let label):
            coreLocalized("“\(label)” is declared by another launch agent or loaded from a different plist.")
        case .symlinkRefused(let path):
            coreLocalized("“\(path)” is a symbolic link and cannot be modified here.")
        case .verificationFailed(let detail):
            coreLocalized("Could not verify the running launch agent state: \(detail)")
        }
    }
}

enum LoadedJobLookup: Equatable, Sendable {
    case notLoaded
    case loaded(plistPath: String)
    case loadedWithoutPath
    case lookupFailed(String)
}

public enum LaunchAgents {
    private static let launchctl = "/bin/launchctl"
    private static let maxPlistBytes = 2 * 1024 * 1024

    public static func isValidLabel(_ label: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_@"))
        return !label.isEmpty
            && !label.hasPrefix("-")
            && label.count <= 255
            && label.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
    }

    public static func userAgentsDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/LaunchAgents", directoryHint: .isDirectory)
    }

    @MainActor
    public static func listAll() async -> [LaunchAgentEntry] {
        let uid = getuid()
        let disabledMap = try? await readDisabledOverrides(uid: uid)
        let liveMap = (try? await readLaunchctlList()) ?? [:]

        let directories: [(LaunchAgentDomain, URL)] = [
            (.userAgent, userAgentsDirectory()),
            (.systemAgent, URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true)),
            (.systemDaemon, URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true)),
        ]

        return await Task.detached(priority: .userInitiated) {
            var rawEntries: [LaunchAgentEntry] = []
            for (domain, directory) in directories {
                guard let urls = try? FileManager.default.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                for url in urls where url.pathExtension.lowercased() == "plist" {
                    guard let (data, identity) = readRegularFileNoFollow(at: url, maxBytes: maxPlistBytes),
                          let entry = parsePlist(
                              data,
                              url: url,
                              domain: domain,
                              disabledOverrides: domain == .userAgent ? (disabledMap ?? [:]) : [:],
                              liveStates: domain == .userAgent ? liveMap : [:],
                              isStatusVerified: domain == .userAgent && disabledMap != nil,
                              fileIdentity: identity
                          )
                    else { continue }
                    rawEntries.append(entry)
                }
            }

            var userLabelCounts: [String: Int] = [:]
            for entry in rawEntries where entry.domain == .userAgent {
                userLabelCounts[entry.label, default: 0] += 1
            }

            let finalized = rawEntries.map { entry -> LaunchAgentEntry in
                let duplicate = entry.domain == .userAgent && (userLabelCounts[entry.label] ?? 0) > 1
                guard duplicate else { return entry }
                return LaunchAgentEntry(
                    id: entry.id,
                    label: entry.label,
                    domain: entry.domain,
                    plistURL: entry.plistURL,
                    program: entry.program,
                    arguments: entry.arguments,
                    runAtLoad: entry.runAtLoad,
                    keepAlive: entry.keepAlive,
                    startIntervalSeconds: entry.startIntervalSeconds,
                    plistDisabled: entry.plistDisabled,
                    launchctlDisabledOverride: entry.launchctlDisabledOverride,
                    runningPID: entry.runningPID,
                    lastExitStatus: entry.lastExitStatus,
                    hasDuplicateLabel: true,
                    isStatusVerified: entry.isStatusVerified,
                    plistDigest: entry.plistDigest,
                    fileIdentity: entry.fileIdentity
                )
            }

            return finalized.sorted {
                if $0.domain != $1.domain {
                    return domainOrder($0.domain) < domainOrder($1.domain)
                }
                return $0.label.localizedStandardCompare($1.label) == .orderedAscending
            }
        }.value
    }

    private static func domainOrder(_ domain: LaunchAgentDomain) -> Int {
        switch domain {
        case .userAgent: 0
        case .systemAgent: 1
        case .systemDaemon: 2
        }
    }

    @MainActor
    public static func setEnabled(_ enabled: Bool, for entry: LaunchAgentEntry) async throws -> LaunchAgentToggleOutcome {
        try verifyManageableUserAgent(entry)
        let uid = getuid()
        let target = "gui/\(uid)/\(entry.label)"

        let lookup = await inspectLoadedJob(target: target)
        try verifyLoadedJobOwnership(lookup, for: entry)

        if enabled {
            _ = try await MacUtilityCommand.run(launchctl, arguments: ["enable", target])
            try verifyManageableUserAgent(entry)
            let bootstrap = try await MacUtilityCommand.execute(
                launchctl, arguments: ["bootstrap", "gui/\(uid)", entry.plistURL.path]
            )
            let liveResult: Result<[String: LaunchctlProcessState], any Error>
            if bootstrap.status == 0 {
                liveResult = .success([:])
            } else {
                do {
                    liveResult = .success(try await readLaunchctlList())
                } catch {
                    liveResult = .failure(error)
                }
            }
            return classifyToggleOutcome(
                enabled: true,
                label: entry.label,
                stepStatus: bootstrap.status,
                stepStderr: String(decoding: bootstrap.stderr, as: UTF8.self),
                liveListResult: liveResult
            )
        } else {
            _ = try await MacUtilityCommand.run(launchctl, arguments: ["disable", target])
            let bootout = try await MacUtilityCommand.execute(launchctl, arguments: ["bootout", target])
            let liveResult: Result<[String: LaunchctlProcessState], any Error>
            if bootout.status == 0 {
                liveResult = .success([:])
            } else {
                do {
                    liveResult = .success(try await readLaunchctlList())
                } catch {
                    liveResult = .failure(error)
                }
            }
            return classifyToggleOutcome(
                enabled: false,
                label: entry.label,
                stepStatus: bootout.status,
                stepStderr: String(decoding: bootout.stderr, as: UTF8.self),
                liveListResult: liveResult
            )
        }
    }

    static func verifyLoadedJobOwnership(_ lookup: LoadedJobLookup, for entry: LaunchAgentEntry) throws {
        switch lookup {
        case .notLoaded:
            return
        case .loaded(let loadedPath):
            let resolvedLoaded = URL(fileURLWithPath: loadedPath).standardizedFileURL.resolvingSymlinksInPath().path
            let resolvedEntry = entry.plistURL.standardizedFileURL.resolvingSymlinksInPath().path
            guard resolvedLoaded == resolvedEntry else {
                throw LaunchAgentsError.ambiguousLabel(entry.label)
            }
        case .loadedWithoutPath:
            throw LaunchAgentsError.ambiguousLabel(entry.label)
        case .lookupFailed(let detail):
            throw LaunchAgentsError.verificationFailed(detail)
        }
    }

    static func classifyLaunchctlPrint(status: Int32?, stdout: String, stderr: String) -> LoadedJobLookup {
        if status == 0 {
            if let path = parseLaunchctlPrintPath(stdout) {
                return .loaded(plistPath: path)
            }
            return .loadedWithoutPath
        }
        let combined = (stderr + "\n" + stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        if status == 113 || combined.localizedCaseInsensitiveContains("Could not find service") {
            return .notLoaded
        }
        let detail = combined.isEmpty
            ? coreLocalized("launchctl print exited with status \(status ?? -1).")
            : combined
        return .lookupFailed(detail)
    }

    static func classifyToggleOutcome(
        enabled: Bool,
        label: String,
        stepStatus: Int32?,
        stepStderr: String,
        liveListResult: Result<[String: LaunchctlProcessState], any Error>
    ) -> LaunchAgentToggleOutcome {
        let trimmedErr = stepStderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if enabled {
            if stepStatus == 0 {
                return .completed(coreLocalized("Enabled and loaded \(label)."))
            }
            if stepStatus == 37, case .success(let live) = liveListResult, live[label] != nil {
                return .completed(coreLocalized("Enabled \(label) (already loaded)."))
            }
            let reason = trimmedErr.isEmpty
                ? coreLocalized("launchctl bootstrap exited with status \(stepStatus ?? -1).")
                : trimmedErr
            return .partial(coreLocalized("Enabled \(label) for future launches, but loading failed: \(reason)"))
        } else {
            if stepStatus == 0 {
                return .completed(coreLocalized("Disabled and unloaded \(label)."))
            }
            if case .success(let live) = liveListResult, live[label] == nil {
                return .completed(coreLocalized("Disabled \(label)."))
            }
            let reason = trimmedErr.isEmpty
                ? coreLocalized("launchctl bootout exited with status \(stepStatus ?? -1).")
                : trimmedErr
            if case .failure = liveListResult {
                return .partial(
                    coreLocalized("Disabled \(label) for future launches, but unloading failed and live status could not be verified: \(reason)")
                )
            }
            return .partial(coreLocalized("Disabled \(label) for future launches, but it is still loaded: \(reason)"))
        }
    }

    static func verifyManageableUserAgent(
        _ entry: LaunchAgentEntry,
        userDirectory: URL = userAgentsDirectory()
    ) throws {
        guard entry.domain.isManageableWithoutAdmin else {
            throw LaunchAgentsError.readOnlyDomain(entry.label)
        }
        guard !entry.hasDuplicateLabel else {
            throw LaunchAgentsError.ambiguousLabel(entry.label)
        }
        guard isValidLabel(entry.label) else {
            throw LaunchAgentsError.invalidLabel(entry.label)
        }
        guard let expectedIdentity = entry.fileIdentity else {
            throw LaunchAgentsError.plistChanged(entry.label)
        }

        let resolvedDir = userDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let parentPath = entry.plistURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        guard parentPath == resolvedDir else {
            throw LaunchAgentsError.plistNotInUserDomain(entry.plistURL.path)
        }

        var st = stat()
        guard lstat(entry.plistURL.path, &st) == 0 else {
            throw LaunchAgentsError.plistChanged(entry.label)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw LaunchAgentsError.symlinkRefused(entry.plistURL.path)
        }

        guard let (liveData, liveIdentity) = readRegularFileNoFollow(at: entry.plistURL, maxBytes: maxPlistBytes),
              liveIdentity == expectedIdentity,
              Data(SHA256.hash(data: liveData)) == entry.plistDigest
        else {
            throw LaunchAgentsError.plistChanged(entry.label)
        }

        let siblingURLs = (try? FileManager.default.contentsOfDirectory(
            at: userDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        var matchingFiles = 0
        for sibling in siblingURLs where sibling.pathExtension.lowercased() == "plist" {
            guard let (data, _) = readRegularFileNoFollow(at: sibling, maxBytes: maxPlistBytes),
                  let parsed = parsePlist(data, url: sibling, domain: .userAgent),
                  parsed.label == entry.label
            else { continue }
            matchingFiles += 1
            if matchingFiles > 1 {
                throw LaunchAgentsError.ambiguousLabel(entry.label)
            }
        }
    }

    @MainActor
    private static func inspectLoadedJob(target: String) async -> LoadedJobLookup {
        do {
            let result = try await MacUtilityCommand.execute(launchctl, arguments: ["print", target])
            return classifyLaunchctlPrint(
                status: result.status,
                stdout: String(decoding: result.stdout, as: UTF8.self),
                stderr: String(decoding: result.stderr, as: UTF8.self)
            )
        } catch {
            return .lookupFailed(error.localizedDescription)
        }
    }

    static func parseLaunchctlPrintPath(_ output: String) -> String? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("path = ") {
                let path = String(trimmed.dropFirst("path = ".count)).trimmingCharacters(in: .whitespaces)
                if !path.isEmpty { return path }
            }
        }
        return nil
    }

    @MainActor
    private static func readDisabledOverrides(uid: UInt32) async throws -> [String: Bool] {
        let data = try await MacUtilityCommand.run(launchctl, arguments: ["print-disabled", "gui/\(uid)"])
        return parsePrintDisabled(String(decoding: data, as: UTF8.self))
    }

    @MainActor
    private static func readLaunchctlList() async throws -> [String: LaunchctlProcessState] {
        let data = try await MacUtilityCommand.run(launchctl, arguments: ["list"])
        return parseLaunchctlList(String(decoding: data, as: UTF8.self))
    }

    static func parsePlist(
        _ data: Data,
        url: URL,
        domain: LaunchAgentDomain,
        disabledOverrides: [String: Bool] = [:],
        liveStates: [String: LaunchctlProcessState] = [:],
        isStatusVerified: Bool = false,
        fileIdentity: FileIdentity? = nil
    ) -> LaunchAgentEntry? {
        guard let raw = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dict = raw as? [String: Any],
              let label = (dict["Label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !label.isEmpty
        else {
            return nil
        }

        let program = dict["Program"] as? String
        let arguments = dict["ProgramArguments"] as? [String] ?? []
        let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? false
        let keepAlive: Bool
        if let boolFlag = dict["KeepAlive"] as? Bool {
            keepAlive = boolFlag
        } else if dict["KeepAlive"] is [String: Any] {
            keepAlive = true
        } else {
            keepAlive = false
        }
        let startInterval = (dict["StartInterval"] as? NSNumber)?.intValue
        let plistDisabled = (dict["Disabled"] as? Bool) ?? false
        let live = liveStates[label]

        return LaunchAgentEntry(
            id: "\(domain.rawValue)-\(url.path)",
            label: label,
            domain: domain,
            plistURL: url.standardizedFileURL,
            program: program,
            arguments: arguments,
            runAtLoad: runAtLoad,
            keepAlive: keepAlive,
            startIntervalSeconds: startInterval,
            plistDisabled: plistDisabled,
            launchctlDisabledOverride: disabledOverrides[label],
            runningPID: live?.pid,
            lastExitStatus: live?.lastExitStatus,
            hasDuplicateLabel: false,
            isStatusVerified: isStatusVerified,
            plistDigest: Data(SHA256.hash(data: data)),
            fileIdentity: fileIdentity
        )
    }

    static func readRegularFileNoFollow(at url: URL, maxBytes: Int) -> (Data, FileIdentity)? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size <= maxBytes
        else { return nil }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                if result.count + count > maxBytes { return nil }
                result.append(buffer, count: count)
            } else if count == 0 {
                return (result, FileIdentity(st))
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
    }

    public static func parsePrintDisabled(_ output: String) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\""),
                  let arrow = trimmed.range(of: "\" => ")
            else { continue }
            let label = String(trimmed[trimmed.index(after: trimmed.startIndex)..<arrow.lowerBound])
            let value = trimmed[arrow.upperBound...].trimmingCharacters(in: .whitespaces).lowercased()
            if value == "disabled" || value == "true" {
                result[label] = true
            } else if value == "enabled" || value == "false" {
                result[label] = false
            }
        }
        return result
    }

    public static func parseLaunchctlList(_ output: String) -> [String: LaunchctlProcessState] {
        var result: [String: LaunchctlProcessState] = [:]
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 3, parts[0] != "PID" else { continue }
            let pid = parts[0] == "-" ? nil : Int32(parts[0])
            let status = parts[1] == "-" ? nil : Int32(parts[1])
            let label = String(parts[2])
            result[label] = LaunchctlProcessState(pid: pid, lastExitStatus: status)
        }
        return result
    }
}
