import Darwin
import Foundation

public struct ProcessStartTime: Equatable, Hashable, Sendable {
    public let seconds: Int
    public let microseconds: Int32

    public init(seconds: Int, microseconds: Int32) {
        self.seconds = seconds
        self.microseconds = microseconds
    }
}

public struct ProcessIdentity: Equatable, Hashable, Sendable {
    public let pid: Int32
    public let uid: UInt32
    public let startTime: ProcessStartTime

    public init(pid: Int32, uid: UInt32, startTime: ProcessStartTime) {
        self.pid = pid
        self.uid = uid
        self.startTime = startTime
    }
}

public struct NetworkPortEntry: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let pid: Int32
    public let command: String
    public let user: String
    public let uid: UInt32?
    public let networkProtocol: String
    public let ipVersion: String
    public let address: String
    public let port: Int
    public let endpoint: String
    public let processIdentity: ProcessIdentity?

    public var canTerminate: Bool { processIdentity != nil }

    public var formattedEndpoint: String {
        if address.contains(":") {
            return "[\(address)]:\(port)"
        }
        return "\(address):\(port)"
    }

    public init(
        id: String,
        pid: Int32,
        command: String,
        user: String,
        uid: UInt32?,
        networkProtocol: String,
        ipVersion: String,
        address: String,
        port: Int,
        endpoint: String,
        processIdentity: ProcessIdentity? = nil
    ) {
        self.id = id
        self.pid = pid
        self.command = command
        self.user = user
        self.uid = uid
        self.networkProtocol = networkProtocol
        self.ipVersion = ipVersion
        self.address = address
        self.port = port
        self.endpoint = endpoint
        self.processIdentity = processIdentity
    }
}

public struct FileLockEntry: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let pid: Int32
    public let command: String
    public let user: String
    public let uid: UInt32?
    public let fd: String
    public let fileType: String
    public let path: String
    public let processIdentity: ProcessIdentity?

    public var canTerminate: Bool { processIdentity != nil }

    public init(
        id: String,
        pid: Int32,
        command: String,
        user: String,
        uid: UInt32?,
        fd: String,
        fileType: String,
        path: String,
        processIdentity: ProcessIdentity? = nil
    ) {
        self.id = id
        self.pid = pid
        self.command = command
        self.user = user
        self.uid = uid
        self.fd = fd
        self.fileType = fileType
        self.path = path
        self.processIdentity = processIdentity
    }
}

public struct ListeningPortsReport: Equatable, Sendable {
    public let entries: [NetworkPortEntry]
    public let warning: String?

    public init(entries: [NetworkPortEntry], warning: String? = nil) {
        self.entries = entries
        self.warning = warning
    }
}

public struct FileLocksReport: Equatable, Sendable {
    public let entries: [FileLockEntry]
    public let warning: String?

    public init(entries: [FileLockEntry], warning: String? = nil) {
        self.entries = entries
        self.warning = warning
    }
}

public enum PortsAndLocksError: Error, Equatable, LocalizedError {
    case protectedProcess(Int32)
    case processChanged(Int32)
    case permissionDenied(Int32)
    case processNotFound(Int32)
    case terminateFailed(Int32, Int32)
    case invalidPath(String)
    case lsofFailed(String)

    public var errorDescription: String? {
        switch self {
        case .protectedProcess(let pid):
            coreLocalized("Process \(pid) cannot be quit from OpenToolbox.")
        case .processChanged(let pid):
            coreLocalized("Process \(pid) changed since it was listed. Refresh and try again.")
        case .permissionDenied(let pid):
            coreLocalized("macOS did not allow quitting process \(pid).")
        case .processNotFound(let pid):
            coreLocalized("Process \(pid) is no longer running.")
        case .terminateFailed(let pid, let code):
            coreLocalized("Could not quit process \(pid) (error \(code)).")
        case .invalidPath(let path):
            coreLocalized("“\(path)” does not exist.")
        case .lsofFailed(let detail):
            detail
        }
    }
}

public enum PortProtocolFilter: String, CaseIterable, Identifiable, Sendable {
    case tcp
    case udp
    case all

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .tcp: coreLocalized("TCP Listening")
        case .udp: coreLocalized("UDP")
        case .all: coreLocalized("All")
        }
    }
}

public enum PortsAndLocks {
    private static let lsof = "/usr/sbin/lsof"

    @MainActor
    public static func listListeningPorts(filter: PortProtocolFilter = .tcp) async throws -> ListeningPortsReport {
        let uid = getuid()
        let selfPID = getpid()

        var entries: [NetworkPortEntry] = []
        var warnings: [String] = []

        if filter == .tcp || filter == .all {
            let (output, before, after) = try await runBracketedLsof(
                arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcuLftPnT"],
                uid: uid
            )
            if let warning = output.warning { warnings.append(warning) }
            entries.append(contentsOf: parsePorts(
                output.stdout,
                defaultProtocol: "TCP",
                currentUID: uid,
                currentPID: selfPID,
                identityLookup: stableIdentityLookup(before: before, after: after, uid: uid)
            ))
        }

        if filter == .udp || filter == .all {
            let (output, before, after) = try await runBracketedLsof(
                arguments: ["-nP", "-iUDP", "-F", "pcuLftPn"],
                uid: uid
            )
            if let warning = output.warning { warnings.append(warning) }
            entries.append(contentsOf: parsePorts(
                output.stdout,
                defaultProtocol: "UDP",
                currentUID: uid,
                currentPID: selfPID,
                identityLookup: stableIdentityLookup(before: before, after: after, uid: uid)
            ))
        }

        var seen: Set<String> = []
        let sorted = entries
            .filter { seen.insert($0.id).inserted }
            .sorted {
                if $0.port != $1.port { return $0.port < $1.port }
                if $0.networkProtocol != $1.networkProtocol { return $0.networkProtocol < $1.networkProtocol }
                if $0.ipVersion != $1.ipVersion { return $0.ipVersion < $1.ipVersion }
                return $0.pid < $1.pid
            }

        let combinedWarning = warnings.isEmpty ? nil : warnings.joined(separator: "\n")
        return ListeningPortsReport(entries: sorted, warning: combinedWarning)
    }

    @MainActor
    public static func listLocks(at url: URL) async throws -> FileLocksReport {
        let path = url.standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw PortsAndLocksError.invalidPath(path)
        }

        let isVolumeMountPoint = MountedVolume.mounted().contains {
            $0.url.standardizedFileURL.path == path
        }

        let arguments: [String]
        if isDirectory.boolValue && !isVolumeMountPoint {
            arguments = ["-nP", "-F", "pcuLftn", "+D", path]
        } else {
            arguments = ["-nP", "-F", "pcuLftn", "--", path]
        }

        let uid = getuid()
        let (output, before, after) = try await runBracketedLsof(arguments: arguments, uid: uid)
        let entries = parseFileLocks(
            output.stdout,
            currentUID: uid,
            currentPID: getpid(),
            identityLookup: stableIdentityLookup(before: before, after: after, uid: uid)
        )
        return FileLocksReport(entries: entries, warning: output.warning)
    }

    struct LsofOutcome: Equatable, Sendable {
        let stdout: String
        let warning: String?
    }

    static func classifyLsofOutput(status: Int32?, stdout: String, stderr: String) throws -> LsofOutcome {
        let trimmedErr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if status == 0 {
            return LsofOutcome(stdout: stdout, warning: trimmedErr.isEmpty ? nil : trimmedErr)
        }
        // lsof exits with status 1 and no diagnostics when zero matching items exist.
        if status == 1 && stdout.isEmpty && trimmedErr.isEmpty {
            return LsofOutcome(stdout: "", warning: nil)
        }
        if !stdout.isEmpty {
            let warning = trimmedErr.isEmpty
                ? coreLocalized("lsof exited with status \(status ?? -1); results may be incomplete.")
                : trimmedErr
            return LsofOutcome(stdout: stdout, warning: warning)
        }
        let detail = trimmedErr.isEmpty
            ? coreLocalized("lsof failed with exit status \(status ?? -1).")
            : trimmedErr
        throw PortsAndLocksError.lsofFailed(detail)
    }

    @MainActor
    private static func runBracketedLsof(
        arguments: [String],
        uid: UInt32
    ) async throws -> (outcome: LsofOutcome, before: [Int32: ProcessIdentity], after: [Int32: ProcessIdentity]) {
        let before = snapshotUserProcesses(uid: uid)
        let result = try await MacUtilityCommand.execute(lsof, arguments: arguments)
        let after = snapshotUserProcesses(uid: uid)
        let stdout = String(decoding: result.stdout, as: UTF8.self)
        let stderr = String(decoding: result.stderr, as: UTF8.self)
        let outcome = try classifyLsofOutput(status: result.status, stdout: stdout, stderr: stderr)
        return (outcome, before, after)
    }

    static func stableIdentityLookup(
        before: [Int32: ProcessIdentity],
        after: [Int32: ProcessIdentity],
        uid: UInt32
    ) -> (Int32) -> ProcessIdentity? {
        { pid in
            guard let pre = before[pid], let post = after[pid], pre == post, pre.uid == uid else {
                return nil
            }
            return pre
        }
    }

    public static func terminateProcess(_ identity: ProcessIdentity) throws {
        try terminateProcess(
            identity,
            currentUID: getuid(),
            currentPID: getpid(),
            liveLookup: Self.processIdentity(for:),
            signal: Darwin.kill
        )
    }

    static func terminateProcess(
        _ identity: ProcessIdentity,
        currentUID: UInt32,
        currentPID: Int32,
        liveLookup: (Int32) -> ProcessIdentity?,
        signal: (Int32, Int32) -> Int32
    ) throws {
        guard identity.pid > 1, identity.pid != currentPID else {
            throw PortsAndLocksError.protectedProcess(identity.pid)
        }
        guard identity.uid == currentUID else {
            throw PortsAndLocksError.permissionDenied(identity.pid)
        }
        guard let live = liveLookup(identity.pid) else {
            throw PortsAndLocksError.processNotFound(identity.pid)
        }
        guard live.uid == currentUID else {
            throw PortsAndLocksError.permissionDenied(identity.pid)
        }
        guard live == identity else {
            throw PortsAndLocksError.processChanged(identity.pid)
        }
        if signal(identity.pid, SIGTERM) != 0 {
            let code = errno
            switch code {
            case ESRCH: throw PortsAndLocksError.processNotFound(identity.pid)
            case EPERM: throw PortsAndLocksError.permissionDenied(identity.pid)
            default: throw PortsAndLocksError.terminateFailed(identity.pid, code)
            }
        }
    }

    public static func parsePorts(
        _ output: String,
        defaultProtocol: String = "TCP",
        currentUID: UInt32,
        currentPID: Int32,
        identityLookup: ((Int32) -> ProcessIdentity?)? = nil
    ) -> [NetworkPortEntry] {
        var results: [NetworkPortEntry] = []
        var seen: Set<String> = []
        var identityCache: [Int32: ProcessIdentity?] = [:]

        func resolvedIdentity(for pid: Int32, reportedUID: UInt32?) -> ProcessIdentity? {
            guard reportedUID == currentUID, pid > 1, pid != currentPID, let lookup = identityLookup else {
                return nil
            }
            if let existing = identityCache[pid] { return existing }
            let computed = lookup(pid).flatMap { candidate in
                candidate.pid == pid && candidate.uid == currentUID ? candidate : nil
            }
            identityCache[pid] = computed
            return computed
        }

        var currentProcessPID: Int32?
        var command = ""
        var user = ""
        var uid: UInt32?

        var fdActive = false
        var ipVersion = ""
        var proto = defaultProtocol
        var name = ""

        func flushFD() {
            defer {
                fdActive = false
                ipVersion = ""
                proto = defaultProtocol
                name = ""
            }
            guard fdActive, let pid = currentProcessPID, !name.isEmpty else { return }
            guard let parsed = parseEndpoint(name) else { return }

            let effectiveProto = proto.isEmpty ? defaultProtocol : proto
            let id = "\(pid)-\(effectiveProto)-\(ipVersion)-\(parsed.address):\(parsed.port)"
            guard seen.insert(id).inserted else { return }

            results.append(NetworkPortEntry(
                id: id,
                pid: pid,
                command: command,
                user: user,
                uid: uid,
                networkProtocol: effectiveProto,
                ipVersion: ipVersion,
                address: parsed.address,
                port: parsed.port,
                endpoint: name,
                processIdentity: resolvedIdentity(for: pid, reportedUID: uid)
            ))
        }

        for rawLine in output.split(whereSeparator: \.isNewline) {
            guard let field = rawLine.first else { continue }
            let value = unescapeLsof(String(rawLine.dropFirst()))

            switch field {
            case "p":
                flushFD()
                currentProcessPID = Int32(value)
                command = ""
                user = ""
                uid = nil
            case "c":
                command = value
            case "u":
                uid = UInt32(value)
            case "L":
                user = value
            case "f":
                flushFD()
                fdActive = true
            case "t":
                ipVersion = value
            case "P":
                proto = value
            case "n":
                name = value
            default:
                break
            }
        }
        flushFD()

        return results
    }

    public static func parseFileLocks(
        _ output: String,
        currentUID: UInt32,
        currentPID: Int32,
        identityLookup: ((Int32) -> ProcessIdentity?)? = nil
    ) -> [FileLockEntry] {
        var results: [FileLockEntry] = []
        var seen: Set<String> = []
        var identityCache: [Int32: ProcessIdentity?] = [:]

        func resolvedIdentity(for pid: Int32, reportedUID: UInt32?) -> ProcessIdentity? {
            guard reportedUID == currentUID, pid > 1, pid != currentPID, let lookup = identityLookup else {
                return nil
            }
            if let existing = identityCache[pid] { return existing }
            let computed = lookup(pid).flatMap { candidate in
                candidate.pid == pid && candidate.uid == currentUID ? candidate : nil
            }
            identityCache[pid] = computed
            return computed
        }

        var currentProcessPID: Int32?
        var command = ""
        var user = ""
        var uid: UInt32?

        var fdActive = false
        var fd = ""
        var fileType = ""
        var path = ""

        func flushFD() {
            defer {
                fdActive = false
                fd = ""
                fileType = ""
                path = ""
            }
            guard fdActive, let pid = currentProcessPID, !path.isEmpty else { return }
            let id = "\(pid)-\(fd)-\(path)"
            guard seen.insert(id).inserted else { return }

            results.append(FileLockEntry(
                id: id,
                pid: pid,
                command: command,
                user: user,
                uid: uid,
                fd: fd,
                fileType: fileType,
                path: path,
                processIdentity: resolvedIdentity(for: pid, reportedUID: uid)
            ))
        }

        for rawLine in output.split(whereSeparator: \.isNewline) {
            guard let field = rawLine.first else { continue }
            let value = unescapeLsof(String(rawLine.dropFirst()))

            switch field {
            case "p":
                flushFD()
                currentProcessPID = Int32(value)
                command = ""
                user = ""
                uid = nil
            case "c":
                command = value
            case "u":
                uid = UInt32(value)
            case "L":
                user = value
            case "f":
                flushFD()
                fdActive = true
                fd = value
            case "t":
                fileType = value
            case "n":
                path = value
            default:
                break
            }
        }
        flushFD()

        return results.sorted {
            if $0.command != $1.command {
                return $0.command.localizedStandardCompare($1.command) == .orderedAscending
            }
            if $0.pid != $1.pid { return $0.pid < $1.pid }
            return $0.path < $1.path
        }
    }

    static func parseEndpoint(_ raw: String) -> (address: String, port: Int)? {
        let localPart = raw.range(of: "->").map { String(raw[..<$0.lowerBound]) } ?? raw
        guard let lastColon = localPart.lastIndex(of: ":") else { return nil }
        let portString = String(localPart[localPart.index(after: lastColon)...])
        guard let port = Int(portString), port > 0, port <= 65_535 else { return nil }

        var host = String(localPart[..<lastColon])
        if host.hasPrefix("["), host.hasSuffix("]"), host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if host.isEmpty { host = "*" }
        return (host, port)
    }

    static func unescapeLsof(_ input: String) -> String {
        guard input.contains("\\") else { return input }
        var bytes: [UInt8] = []
        let utf8 = Array(input.utf8)
        var i = 0
        while i < utf8.count {
            if utf8[i] == UInt8(ascii: "\\"),
               i + 3 < utf8.count,
               utf8[i + 1] == UInt8(ascii: "x"),
               let hi = hexNibble(utf8[i + 2]),
               let lo = hexNibble(utf8[i + 3])
            {
                bytes.append((hi << 4) | lo)
                i += 4
            } else {
                bytes.append(utf8[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    static func processIdentity(for pid: Int32) -> ProcessIdentity? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        let result = mib.withUnsafeMutableBufferPointer { buffer in
            sysctl(buffer.baseAddress, UInt32(buffer.count), &info, &size, nil, 0)
        }
        guard result == 0,
              size == MemoryLayout<kinfo_proc>.size,
              info.kp_proc.p_pid == pid
        else { return nil }
        return ProcessIdentity(
            pid: pid,
            uid: info.kp_eproc.e_ucred.cr_uid,
            startTime: ProcessStartTime(
                seconds: info.kp_proc.p_starttime.tv_sec,
                microseconds: info.kp_proc.p_starttime.tv_usec
            )
        )
    }

    private static func snapshotUserProcesses(uid: UInt32) -> [Int32: ProcessIdentity] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: uid)]
        var size = 0
        let probe = mib.withUnsafeMutableBufferPointer { buffer in
            sysctl(buffer.baseAddress, UInt32(buffer.count), nil, &size, nil, 0)
        }
        guard probe == 0, size > 0 else { return [:] }

        let stride = MemoryLayout<kinfo_proc>.stride
        let capacity = (size / stride) + 16
        var entries = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        var actualSize = capacity * stride

        let fetched = mib.withUnsafeMutableBufferPointer { mibBuffer in
            entries.withUnsafeMutableBytes { rawBuffer in
                sysctl(mibBuffer.baseAddress, UInt32(mibBuffer.count), rawBuffer.baseAddress, &actualSize, nil, 0)
            }
        }
        guard fetched == 0 else { return [:] }

        let count = actualSize / stride
        var map: [Int32: ProcessIdentity] = [:]
        map.reserveCapacity(count)
        for index in 0..<count {
            let entry = entries[index]
            let pid = entry.kp_proc.p_pid
            let procUID = entry.kp_eproc.e_ucred.cr_uid
            guard pid > 0, procUID == uid else { continue }
            map[pid] = ProcessIdentity(
                pid: pid,
                uid: procUID,
                startTime: ProcessStartTime(
                    seconds: entry.kp_proc.p_starttime.tv_sec,
                    microseconds: entry.kp_proc.p_starttime.tv_usec
                )
            )
        }
        return map
    }
}
