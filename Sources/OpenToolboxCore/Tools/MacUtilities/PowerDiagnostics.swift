import Foundation

public struct PowerAssertionEntry: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let pid: Int32
    public let processName: String
    public let assertionType: String
    public let duration: String
    public let name: String?
    public let details: String?

    public var blocksSleep: Bool {
        Self.sleepBlockingTypes.contains(assertionType)
    }

    private static let sleepBlockingTypes: Set<String> = [
        "PreventUserIdleSystemSleep",
        "PreventUserIdleDisplaySleep",
        "PreventSystemSleep",
        "PreventDiskIdle",
        "NoIdleSleepAssertion",
        "NoDisplaySleepAssertion",
        "PreventSystemSleepAssertion",
        "InteractivePushServiceTask",
    ]

    public init(
        id: String,
        pid: Int32,
        processName: String,
        assertionType: String,
        duration: String,
        name: String?,
        details: String? = nil
    ) {
        self.id = id
        self.pid = pid
        self.processName = processName
        self.assertionType = assertionType
        self.duration = duration
        self.name = name
        self.details = details
    }
}

public struct KernelAssertionEntry: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let description: String
    public let owner: String?

    public init(id: String, description: String, owner: String?) {
        self.id = id
        self.description = description
        self.owner = owner
    }
}

public struct PowerAssertionsReport: Equatable, Sendable {
    public let systemFlags: [String: Bool]
    public let assertions: [PowerAssertionEntry]
    public let kernelAssertions: [KernelAssertionEntry]

    public var sleepBlockers: [PowerAssertionEntry] {
        assertions.filter(\.blocksSleep)
    }

    public init(
        systemFlags: [String: Bool],
        assertions: [PowerAssertionEntry],
        kernelAssertions: [KernelAssertionEntry]
    ) {
        self.systemFlags = systemFlags
        self.assertions = assertions
        self.kernelAssertions = kernelAssertions
    }
}

public enum PowerEventKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case sleep
    case wake
    case darkWake

    public var localizedTitle: String {
        switch self {
        case .sleep: coreLocalized("Sleep")
        case .wake: coreLocalized("Wake")
        case .darkWake: coreLocalized("Dark Wake")
        }
    }
}

public struct PowerLogEvent: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let timestamp: String
    public let date: Date?
    public let kind: PowerEventKind
    public let reason: String?
    public let powerSource: String?
    public let chargePercent: Int?
    public let durationSeconds: Int?
    public let summary: String

    public init(
        id: String,
        timestamp: String,
        date: Date?,
        kind: PowerEventKind,
        reason: String?,
        powerSource: String?,
        chargePercent: Int?,
        durationSeconds: Int?,
        summary: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.date = date
        self.kind = kind
        self.reason = reason
        self.powerSource = powerSource
        self.chargePercent = chargePercent
        self.durationSeconds = durationSeconds
        self.summary = summary
    }
}

public enum PowerDiagnostics {
    private static let pmset = "/usr/bin/pmset"

    @MainActor
    public static func readAssertions() async throws -> PowerAssertionsReport {
        let data = try await MacUtilityCommand.run(pmset, arguments: ["-g", "assertions"])
        return parseAssertions(String(decoding: data, as: UTF8.self))
    }

    @MainActor
    public static func readLog(limit: Int = 100) async throws -> [PowerLogEvent] {
        let data = try await MacUtilityCommand.run(pmset, arguments: ["-g", "log"])
        return parseLog(String(decoding: data, as: UTF8.self), limit: limit)
    }

    public static func parseAssertions(_ output: String) -> PowerAssertionsReport {
        enum Section {
            case none
            case systemWide
            case processes
            case kernel
        }

        var section: Section = .none
        var systemFlags: [String: Bool] = [:]
        var assertions: [PowerAssertionEntry] = []
        var kernelAssertions: [KernelAssertionEntry] = []

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if trimmed.hasPrefix("Assertion status system-wide:") {
                section = .systemWide
                continue
            } else if trimmed.hasPrefix("Listed by owning process:") {
                section = .processes
                continue
            } else if trimmed.hasPrefix("Kernel Assertions:") {
                section = .kernel
                continue
            } else if trimmed.hasPrefix("Idle sleep preventers:") {
                section = .none
                continue
            }

            switch section {
            case .systemWide:
                let parts = trimmed.split(whereSeparator: \.isWhitespace)
                if parts.count == 2, let value = Int(parts[1]) {
                    systemFlags[String(parts[0])] = value != 0
                }
            case .processes:
                if trimmed.hasPrefix("pid ") {
                    if let parsed = parseProcessAssertion(trimmed, index: assertions.count) {
                        assertions.append(parsed)
                    }
                } else if trimmed.hasPrefix("Details:"), !assertions.isEmpty {
                    let detail = trimmed.dropFirst("Details:".count).trimmingCharacters(in: .whitespaces)
                    if !detail.isEmpty {
                        let last = assertions.removeLast()
                        assertions.append(PowerAssertionEntry(
                            id: last.id,
                            pid: last.pid,
                            processName: last.processName,
                            assertionType: last.assertionType,
                            duration: last.duration,
                            name: last.name,
                            details: detail
                        ))
                    }
                }
            case .kernel:
                if let kernel = parseKernelAssertion(trimmed, index: kernelAssertions.count) {
                    kernelAssertions.append(kernel)
                }
            case .none:
                break
            }
        }

        return PowerAssertionsReport(
            systemFlags: systemFlags,
            assertions: assertions,
            kernelAssertions: kernelAssertions
        )
    }

    private static func parseProcessAssertion(_ line: String, index: Int) -> PowerAssertionEntry? {
        guard line.hasPrefix("pid ") else { return nil }
        let afterPid = line.dropFirst(4)
        guard let openParen = afterPid.firstIndex(of: "("),
              let pid = Int32(afterPid[..<openParen]),
              let closeBracketRange = afterPid.range(of: "): [")
        else { return nil }

        let processName = String(afterPid[afterPid.index(after: openParen)..<closeBracketRange.lowerBound])
        let afterBracketOpen = afterPid[closeBracketRange.upperBound...]
        guard let closeBracket = afterBracketOpen.firstIndex(of: "]") else { return nil }

        let handleToken = String(afterBracketOpen[..<closeBracket])
        let remainder = afterBracketOpen[afterBracketOpen.index(after: closeBracket)...]
            .trimmingCharacters(in: .whitespaces)

        let tokens = remainder.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard tokens.count >= 2 else { return nil }

        let duration = String(tokens[0])
        let assertionType = String(tokens[1])
        var name: String?

        if tokens.count == 3 {
            let tail = String(tokens[2])
            if let namedRange = tail.range(of: "named:") {
                var rawName = tail[namedRange.upperBound...].trimmingCharacters(in: .whitespaces)
                if rawName.hasPrefix("\""), rawName.hasSuffix("\""), rawName.count >= 2 {
                    rawName = String(rawName.dropFirst().dropLast())
                }
                if !rawName.isEmpty { name = rawName }
            }
        }

        return PowerAssertionEntry(
            id: "\(pid)-\(handleToken)-\(index)",
            pid: pid,
            processName: processName,
            assertionType: assertionType,
            duration: duration,
            name: name
        )
    }

    private static func parseKernelAssertion(_ line: String, index: Int) -> KernelAssertionEntry? {
        guard line.hasPrefix("id=") else { return nil }
        let idToken = line.dropFirst(3).prefix { !$0.isWhitespace }
        guard !idToken.isEmpty else { return nil }

        let description = extractField("description=", from: line, stoppedBy: ["owner="])
        let owner = extractField("owner=", from: line, stoppedBy: [])
        let finalDescription = description ?? line

        return KernelAssertionEntry(
            id: "\(idToken)-\(index)",
            description: finalDescription,
            owner: owner
        )
    }

    private static func extractField(_ key: String, from line: String, stoppedBy stops: [String]) -> String? {
        guard let keyRange = line.range(of: key) else { return nil }
        var slice = line[keyRange.upperBound...]
        for stop in stops {
            if let stopRange = slice.range(of: stop) {
                slice = slice[..<stopRange.lowerBound]
            }
        }
        let value = slice.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    public static func parseLog(_ output: String, limit: Int = 100) -> [PowerLogEvent] {
        guard limit > 0 else { return [] }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"

        var events: [PowerLogEvent] = []
        let lines = output.split(whereSeparator: \.isNewline)

        for (index, rawLine) in lines.enumerated().reversed() {
            if events.count >= limit { break }
            let line = String(rawLine)
            guard line.count > 26 else { continue }

            let tsEnd = line.index(line.startIndex, offsetBy: 25)
            let timestamp = String(line[..<tsEnd])
            guard timestamp.first?.isNumber == true,
                  line[tsEnd].isWhitespace
            else { continue }

            let afterTimestamp = line[tsEnd...].drop(while: \.isWhitespace)
            let kind: PowerEventKind
            let detailStart: Substring
            if afterTimestamp.hasPrefix("DarkWake"),
               let next = afterTimestamp.dropFirst("DarkWake".count).first, next.isWhitespace
            {
                kind = .darkWake
                detailStart = afterTimestamp.dropFirst("DarkWake".count)
            } else if afterTimestamp.hasPrefix("Wake"),
                      let next = afterTimestamp.dropFirst("Wake".count).first, next.isWhitespace
            {
                let rest = afterTimestamp.dropFirst("Wake".count).drop(while: \.isWhitespace)
                if rest.hasPrefix("Requests") || rest.hasPrefix("Request") { continue }
                kind = .wake
                detailStart = rest
            } else if afterTimestamp.hasPrefix("Sleep"),
                      let next = afterTimestamp.dropFirst("Sleep".count).first, next.isWhitespace
            {
                kind = .sleep
                detailStart = afterTimestamp.dropFirst("Sleep".count)
            } else {
                continue
            }

            let detail = detailStart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !detail.isEmpty else { continue }

            let reason = extractPowerReason(from: detail)
            let powerSource = extractPowerSource(from: detail)
            let charge = extractChargePercent(from: detail)
            let duration = extractDurationSeconds(from: detail)
            let date = formatter.date(from: timestamp)

            events.append(PowerLogEvent(
                id: "\(timestamp)-\(kind.rawValue)-\(index)",
                timestamp: timestamp,
                date: date,
                kind: kind,
                reason: reason,
                powerSource: powerSource,
                chargePercent: charge,
                durationSeconds: duration,
                summary: detail
            ))
        }

        return events
    }

    private static func extractPowerReason(from detail: String) -> String? {
        guard let dueRange = detail.range(of: "due to ", options: .caseInsensitive) else {
            return nil
        }
        var rest = detail[dueRange.upperBound...].trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("'") {
            rest.removeFirst()
            if let closingQuote = rest.firstIndex(of: "'") {
                let quoted = String(rest[..<closingQuote]).trimmingCharacters(in: .whitespaces)
                return quoted.isEmpty ? nil : quoted
            }
        }
        if let usingRange = rest.range(of: " Using ", options: .caseInsensitive) {
            rest = String(rest[..<usingRange.lowerBound])
        }
        if let colonRange = rest.range(of: ":") {
            let prefix = String(rest[..<colonRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty { rest = prefix }
        }
        let cleaned = rest.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "/")))
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func extractPowerSource(from detail: String) -> String? {
        if detail.range(of: "Using AC", options: .caseInsensitive) != nil {
            return "AC"
        }
        if detail.range(of: "Using BATT", options: .caseInsensitive) != nil {
            return "Battery"
        }
        return nil
    }

    private static func extractChargePercent(from detail: String) -> Int? {
        guard let range = detail.range(of: "(Charge:", options: .caseInsensitive) else { return nil }
        let after = detail[range.upperBound...].drop(while: \.isWhitespace)
        let digits = after.prefix { $0.isNumber }
        return Int(digits)
    }

    private static func extractDurationSeconds(from detail: String) -> Int? {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(" secs") else { return nil }
        let beforeSuffix = trimmed.dropLast(" secs".count)
        let digits = beforeSuffix.reversed().prefix { $0.isNumber }.reversed()
        return Int(String(digits))
    }
}
