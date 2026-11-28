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
    public let canTerminate: Bool
    public let startTime: ProcessStartTime?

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
        canTerminate: Bool,
        startTime: ProcessStartTime? = nil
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
        self.canTerminate = canTerminate
        self.startTime = startTime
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
    public let canTerminate: Bool
    public let startTime: ProcessStartTime?

    public init(
        id: String,
        pid: Int32,
        command: String,
        user: String,
        uid: UInt32?,
        fd: String,
        fileType: String,
        path: String,
        canTerminate: Bool,
        startTime: ProcessStartTime? = nil
    ) {
        self.id = id
        self.pid = pid
        self.command = command
        self.user = user
        self.uid = uid
        self.fd = fd
        self.fileType = fileType
        self.path = path
        self.canTerminate = canTerminate
        self.startTime = startTime
    }
}

public enum PortsAndLocksError: Error, Equatable, LocalizedError {
    case protectedProcess(Int32)
    case processChanged(Int32)
    case permissionDenied(Int32)
    case processNotFound(Int32)
    case terminateFailed(Int32, Int32)
    case invalidPath(String)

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
    public static func listListeningPorts(filter: PortProtocolFilter = .tcp) async throws -> [NetworkPortEntry] {
        let uid = getuid()
        let selfPID = getpid()

        var entries: [NetworkPortEntry] = []

        if filter == .tcp || filter == .all {
            let output = try await runLsof(arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcuLftPnT"])
            entries.append(contentsOf: parsePorts(
                output,
                defaultProtocol: "TCP",
                currentUID: uid,
                currentPID: selfPID,
                startTimeLookup: Self.processStartTime(for:)
            ))
        }

        if filter == .udp || filter == .all {
            let output = try await runLsof(arguments: ["-nP", "-iUDP", "-F", "pcuLftPn"])
            entries.append(contentsOf: parsePorts(
                output,
                defaultProtocol: "UDP",
                currentUID: uid,
                currentPID: selfPID,
                startTimeLookup: Self.processStartTime(for:)
            ))
        }

        var seen: Set<String> = []
        return entries
            .filter { seen.insert($0.id).inserted }
            .sorted {
                if $0.port != $1.port { return $0.port < $1.port }
                if $0.networkProtocol != $1.networkProtocol { return $0.networkProtocol < $1.networkProtocol }
                return $0.pid < $1.pid
            }
    }

    @MainActor
    public static func listLocks(at url: URL) async throws -> [FileLockEntry] {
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

        let output = try await runLsof(arguments: arguments)
        return parseFileLocks(
            output,
            currentUID: getuid(),
            currentPID: getpid(),
            startTimeLookup: Self.processStartTime(for:)
        )
    }

    @MainActor
    private static func runLsof(arguments: [String]) async throws -> String {
        let result = try await MacUtilityCommand.execute(lsof, arguments: arguments)
        let stdout = String(decoding: result.stdout, as: UTF8.self)
        if result.status == 0 {
            return stdout
        }
        // lsof exits with status 1 when zero matching sockets or open files are found.
        if result.status == 1, stdout.isEmpty {
            return ""
        }
        if !stdout.isEmpty {
            return stdout
        }
        let stderr = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw NSError(
            domain: "OpenToolbox.PortsAndLocks",
            code: Int(result.status ?? -1),
            userInfo: [
                NSLocalizedDescriptionKey: stderr.isEmpty
                    ? coreLocalized("lsof failed with exit status \(result.status ?? -1).")
                    : stderr,
            ]
        )
    }

    public static func terminateProcess(pid: Int32, expectedStart: ProcessStartTime?) throws {
        let selfPID = getpid()
        guard pid > 1, pid != selfPID else {
            throw PortsAndLocksError.protectedProcess(pid)
        }
        guard let live = processInfo(for: pid) else {
            throw PortsAndLocksError.processNotFound(pid)
        }
        guard live.uid == getuid() else {
            throw PortsAndLocksError.permissionDenied(pid)
        }
        if let expectedStart, live.startTime != expectedStart {
            throw PortsAndLocksError.processChanged(pid)
        }
        if kill(pid, SIGTERM) != 0 {
            let code = errno
            switch code {
            case ESRCH: throw PortsAndLocksError.processNotFound(pid)
            case EPERM: throw PortsAndLocksError.permissionDenied(pid)
            default: throw PortsAndLocksError.terminateFailed(pid, code)
            }
        }
    }

    public static func parsePorts(
        _ output: String,
        defaultProtocol: String = "TCP",
        currentUID: UInt32,
        currentPID: Int32,
        startTimeLookup: ((Int32) -> ProcessStartTime?)? = nil
    ) -> [NetworkPortEntry] {
        var results: [NetworkPortEntry] = []
        var seen: Set<String> = []
        var startTimeCache: [Int32: ProcessStartTime?] = [:]

        func cachedStartTime(for pid: Int32) -> ProcessStartTime? {
            guard let lookup = startTimeLookup else { return nil }
            if let existing = startTimeCache[pid] { return existing }
            let computed = lookup(pid)
            startTimeCache[pid] = computed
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
            let id = "\(pid)-\(effectiveProto)-\(parsed.address):\(parsed.port)"
            guard seen.insert(id).inserted else { return }

            let terminable = (uid == currentUID) && pid > 1 && pid != currentPID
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
                canTerminate: terminable,
                startTime: terminable ? cachedStartTime(for: pid) : nil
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
        startTimeLookup: ((Int32) -> ProcessStartTime?)? = nil
    ) -> [FileLockEntry] {
        var results: [FileLockEntry] = []
        var seen: Set<String> = []
        var startTimeCache: [Int32: ProcessStartTime?] = [:]

        func cachedStartTime(for pid: Int32) -> ProcessStartTime? {
            guard let lookup = startTimeLookup else { return nil }
            if let existing = startTimeCache[pid] { return existing }
            let computed = lookup(pid)
            startTimeCache[pid] = computed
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

            let terminable = (uid == currentUID) && pid > 1 && pid != currentPID
            results.append(FileLockEntry(
                id: id,
                pid: pid,
                command: command,
                user: user,
                uid: uid,
                fd: fd,
                fileType: fileType,
                path: path,
                canTerminate: terminable,
                startTime: terminable ? cachedStartTime(for: pid) : nil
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

    private static func processStartTime(for pid: Int32) -> ProcessStartTime? {
        processInfo(for: pid)?.startTime
    }

    private static func processInfo(for pid: Int32) -> (uid: UInt32, startTime: ProcessStartTime)? {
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
        return (
            uid: info.kp_eproc.e_ucred.cr_uid,
            startTime: ProcessStartTime(
                seconds: info.kp_proc.p_starttime.tv_sec,
                microseconds: info.kp_proc.p_starttime.tv_usec
            )
        )
    }
}
