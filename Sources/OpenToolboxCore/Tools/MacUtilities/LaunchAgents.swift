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

    public var isEffectivelyDisabled: Bool {
        launchctlDisabledOverride ?? plistDisabled
    }

    public var commandSummary: String? {
        if !arguments.isEmpty {
            return arguments.joined(separator: " ")
        }
        return program
    }

    public init(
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
        lastExitStatus: Int32?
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

public enum LaunchAgentsError: Error, Equatable, LocalizedError {
    case readOnlyDomain(String)
    case invalidLabel(String)
    case plistNotInUserDomain(String)
    case plistChanged(String)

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
        }
    }
}

public enum LaunchAgents {
    private static let launchctl = "/bin/launchctl"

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
        let disabledMap = (try? await readDisabledOverrides(uid: uid)) ?? [:]
        let liveMap = (try? await readLaunchctlList()) ?? [:]

        let directories: [(LaunchAgentDomain, URL)] = [
            (.userAgent, userAgentsDirectory()),
            (.systemAgent, URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true)),
            (.systemDaemon, URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true)),
        ]

        return await Task.detached(priority: .userInitiated) {
            var entries: [LaunchAgentEntry] = []
            for (domain, directory) in directories {
                guard let urls = try? FileManager.default.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                for url in urls where url.pathExtension.lowercased() == "plist" {
                    guard let data = try? Data(contentsOf: url),
                          let entry = parsePlist(
                              data,
                              url: url,
                              domain: domain,
                              disabledOverrides: domain == .userAgent ? disabledMap : [:],
                              liveStates: domain == .userAgent ? liveMap : [:]
                          )
                    else { continue }
                    entries.append(entry)
                }
            }
            return entries.sorted {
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
    public static func setEnabled(_ enabled: Bool, for entry: LaunchAgentEntry) async throws {
        try verifyManageableUserAgent(entry)
        let uid = getuid()
        let target = "gui/\(uid)/\(entry.label)"
        if enabled {
            _ = try await MacUtilityCommand.run(launchctl, arguments: ["enable", target])
            let bootstrap = try await MacUtilityCommand.execute(
                launchctl, arguments: ["bootstrap", "gui/\(uid)", entry.plistURL.path]
            )
            // Status 37 (EALREADY) or 5 when already bootstrapped is harmless after enabling.
            if bootstrap.status != 0 && bootstrap.status != 37 {
                let live = (try? await readLaunchctlList()) ?? [:]
                if live[entry.label] == nil {
                    let detail = String(decoding: bootstrap.stderr, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !detail.isEmpty {
                        throw NSError(
                            domain: "OpenToolbox.LaunchAgents",
                            code: Int(bootstrap.status ?? -1),
                            userInfo: [NSLocalizedDescriptionKey: detail]
                        )
                    }
                }
            }
        } else {
            _ = try await MacUtilityCommand.run(launchctl, arguments: ["disable", target])
            _ = try await MacUtilityCommand.execute(launchctl, arguments: ["bootout", target])
        }
    }

    static func verifyManageableUserAgent(
        _ entry: LaunchAgentEntry,
        userDirectory: URL = userAgentsDirectory()
    ) throws {
        guard entry.domain.isManageableWithoutAdmin else {
            throw LaunchAgentsError.readOnlyDomain(entry.label)
        }
        guard isValidLabel(entry.label) else {
            throw LaunchAgentsError.invalidLabel(entry.label)
        }
        let resolvedDir = userDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedFile = entry.plistURL.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = resolvedDir.hasSuffix("/") ? resolvedDir : resolvedDir + "/"
        guard resolvedFile.hasPrefix(prefix) else {
            throw LaunchAgentsError.plistNotInUserDomain(entry.plistURL.path)
        }
        guard let data = try? Data(contentsOf: entry.plistURL),
              let reparsed = parsePlist(data, url: entry.plistURL, domain: .userAgent),
              reparsed.label == entry.label
        else {
            throw LaunchAgentsError.plistChanged(entry.label)
        }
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

    public static func parsePlist(
        _ data: Data,
        url: URL,
        domain: LaunchAgentDomain,
        disabledOverrides: [String: Bool] = [:],
        liveStates: [String: LaunchctlProcessState] = [:]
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
            lastExitStatus: live?.lastExitStatus
        )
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
