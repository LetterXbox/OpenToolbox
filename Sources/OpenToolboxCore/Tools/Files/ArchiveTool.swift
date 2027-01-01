import Darwin
import Foundation

public enum ArchiveFormat: String, CaseIterable, Sendable, Identifiable {
    case zip
    case sevenZip
    case tar

    public var id: String { rawValue }

    public var sevenZipType: String {
        switch self {
        case .zip: "zip"
        case .sevenZip: "7z"
        case .tar: "tar"
        }
    }

    public var fileExtension: String {
        switch self {
        case .zip: "zip"
        case .sevenZip: "7z"
        case .tar: "tar"
        }
    }

    public var supportsPassword: Bool {
        self != .tar
    }
}

public enum ArchiveCompressionLevel: Int, CaseIterable, Sendable, Identifiable {
    case store = 0
    case fast = 1
    case balanced = 5
    case maximum = 9

    public var id: Int { rawValue }
}

public enum ArchiveToolError: Error, Equatable, LocalizedError {
    case noInputs
    case allInputsExcluded
    case emptyArchive
    case unsafeArchiveEntry(String)
    case wrongPassword
    case passwordUnsupportedForFormat
    case invalidPassword

    public var errorDescription: String? {
        switch self {
        case .noInputs:
            coreLocalized("Choose at least one file or folder.")
        case .allInputsExcluded:
            coreLocalized("All selected items are excluded. Choose other items or turn off Exclude Mac metadata.")
        case .emptyArchive:
            coreLocalized("The archive did not contain any files.")
        case .unsafeArchiveEntry(let path):
            coreLocalized("The archive contains an unsupported link or special file (\(path)) and was not extracted.")
        case .wrongPassword:
            coreLocalized("The archive password is missing or incorrect.")
        case .passwordUnsupportedForFormat:
            coreLocalized("TAR archives do not support password encryption.")
        case .invalidPassword:
            coreLocalized("Archive passwords cannot contain line breaks.")
        }
    }
}

public struct ArchiveExtractResult: Equatable, Sendable {
    public let output: URL
    public let extractedFileCount: Int

    public init(output: URL, extractedFileCount: Int) {
        self.output = output
        self.extractedFileCount = extractedFileCount
    }
}

/// Creates and extracts archives (ZIP, 7z, RAR, TAR, GZ, BZ2, XZ) via on-demand `7zz`.
public enum ArchiveTool {
    public typealias Runner = @Sendable (URL, [String], Data?) async throws -> EngineProcessResult

    public static let defaultRunner: Runner = { exe, args, stdinData in
        try await EngineProcess.run(exe, arguments: args, standardInput: stdinData)
    }

    public static func compressArguments(
        inputs: [URL],
        destination: URL,
        format: ArchiveFormat,
        level: ArchiveCompressionLevel,
        hasPassword: Bool,
        excludeMacMetadata: Bool = false
    ) throws -> [String] {
        guard !inputs.isEmpty else { throw ArchiveToolError.noInputs }
        if hasPassword, !format.supportsPassword {
            throw ArchiveToolError.passwordUnsupportedForFormat
        }
        var args = [
            "a",
            "-t\(format.sevenZipType)",
            "-mx=\(level.rawValue)",
            "-y",
            "-bd",
            "-spd",
        ]
        if excludeMacMetadata {
            guard inputs.contains(where: { input in
                let name = input.lastPathComponent
                return name != ".DS_Store" && name != "__MACOSX" && !name.hasPrefix("._")
            }) else { throw ArchiveToolError.allInputsExcluded }
            // 7-Zip needs the local w override for this pattern while -spd keeps input paths literal.
            args += ["-ssc", "-xr!.DS_Store", "-xr!__MACOSX", "-xrw!._*"]
        }
        if hasPassword {
            if format == .zip {
                args.append("-mem=AES256")
            } else if format == .sevenZip {
                args.append("-mhe=on")
            }
            args.append("-p")
        }
        args.append("--")
        args.append(destination.path)
        args.append(contentsOf: inputs.map(\.path))
        return args
    }

    public static func extractArguments(
        archive: URL,
        destinationDirectory: URL,
        skipsZIPLinks: Bool = false
    ) -> [String] {
        ["x", "-y", "-bd", "-spd"]
            + (skipsZIPLinks ? ["-tzip", "-snl-"] : [])
            + ["-o\(destinationDirectory.path)", "--", archive.path]
    }

    public static func compress(
        _ inputs: [URL],
        archiveName: String,
        format: ArchiveFormat,
        level: ArchiveCompressionLevel = .balanced,
        excludeMacMetadata: Bool = false,
        password: String? = nil,
        executable: URL,
        output: OutputDirectory,
        tool: ToolID,
        runner: Runner = defaultRunner
    ) async throws -> URL {
        guard !inputs.isEmpty else { throw ArchiveToolError.noInputs }
        let secret = password ?? ""
        if secret.contains("\n") || secret.contains("\r") {
            throw ArchiveToolError.invalidPassword
        }
        let baseName = archiveName.trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = baseName.isEmpty
            ? (inputs.count == 1 ? inputs[0].deletingPathExtension().lastPathComponent : "Archive")
            : baseName
        let preferredName = stem.hasSuffix(".\(format.fileExtension)") ? stem : "\(stem).\(format.fileExtension)"

        let staging = try FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: output.baseDirectory,
            create: true
        )
        defer { try? FileManager.default.removeItem(at: staging) }

        let tempArchive = staging.appending(path: "archive.\(format.fileExtension)", directoryHint: .notDirectory)
        let args = try compressArguments(
            inputs: inputs,
            destination: tempArchive,
            format: format,
            level: level,
            hasPassword: !secret.isEmpty,
            excludeMacMetadata: excludeMacMetadata
        )
        let stdinData = secret.isEmpty ? nil : Data("\(secret)\n\(secret)\n".utf8)
        let result = try await runner(executable, args, stdinData)
        guard result.exitCode == 0 else {
            throw EngineProcessError.failed(
                command: executable.lastPathComponent,
                exitCode: result.exitCode,
                detail: sanitizeError(result.stderrString.isEmpty ? result.stdoutString : result.stderrString, password: password)
            )
        }
        return try output.writeNewFile(for: tool, preferredName: preferredName) { destination in
            try FileManager.default.moveItem(at: tempArchive, to: destination)
            try Task.checkCancellation()
        }
    }

    public static func extract(
        _ archive: URL,
        password: String? = nil,
        executable: URL,
        output: OutputDirectory,
        tool: ToolID,
        encloseSingleFile: Bool = false,
        runner: Runner = defaultRunner
    ) async throws -> ArchiveExtractResult {
        let secret = password ?? ""
        if secret.contains("\n") || secret.contains("\r") {
            throw ArchiveToolError.invalidPassword
        }
        let staging = try FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: output.baseDirectory,
            create: true
        )
        defer { try? FileManager.default.removeItem(at: staging) }

        let extractRoot = staging.appending(path: "extracted", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extractRoot, withIntermediateDirectories: false)

        let stdinData = Data("\(secret)\n".utf8)
        let links = try await ArchiveLinks.read(
            from: archive, password: password, executable: executable, standardInput: stdinData, runner: runner)
        let args = extractArguments(
            archive: archive, destinationDirectory: extractRoot, skipsZIPLinks: links != nil)
        let result = try await runner(executable, args, stdinData)
        try checkExtraction(result, executable: executable, password: password)

        var fileCount = try auditExtractedTree(at: extractRoot)
        if let links {
            guard fileCount == links.fileCount else {
                throw ArchiveToolError.unsafeArchiveEntry(links.targets[0].path)
            }
            try links.create(in: extractRoot)
            fileCount += links.targets.count
        }
        let topEntries = try FileManager.default.contentsOfDirectory(atPath: extractRoot.path)
        guard !topEntries.isEmpty else { throw ArchiveToolError.emptyArchive }

        if !encloseSingleFile && topEntries.count == 1 {
            let only = extractRoot.appending(path: topEntries[0])
            var info = stat()
            guard lstat(only.path, &info) == 0 else { throw POSIXError(.EIO) }
            if (info.st_mode & S_IFMT) == S_IFREG {
                let saved = try output.writeNewFile(for: tool, preferredName: topEntries[0]) { destination in
                    try FileManager.default.moveItem(at: only, to: destination)
                    try Task.checkCancellation()
                }
                return ArchiveExtractResult(output: saved, extractedFileCount: max(fileCount, 1))
            }
        }

        let folderName = archiveStem(for: archive)
        let savedFolder = try output.writeNewDirectory(for: tool, preferredName: folderName) { destination in
            for entry in topEntries {
                try Task.checkCancellation()
                try FileManager.default.moveItem(
                    at: extractRoot.appending(path: entry),
                    to: destination.appending(path: entry)
                )
            }
            try Task.checkCancellation()
        }
        return ArchiveExtractResult(output: savedFolder, extractedFileCount: fileCount)
    }

    static func checkExtraction(_ result: EngineProcessResult, executable: URL, password: String? = nil) throws {
        guard result.exitCode != 0 else { return }
        if isWrongPassword(result.stderrString + "\n" + result.stdoutString) {
            throw ArchiveToolError.wrongPassword
        }
        throw EngineProcessError.failed(
            command: executable.lastPathComponent,
            exitCode: result.exitCode,
            detail: sanitizeError(result.stderrString.isEmpty ? result.stdoutString : result.stderrString, password: password)
        )
    }

    static func auditExtractedTree(at root: URL) throws -> Int {
        var rootInfo = stat()
        guard lstat(root.path, &rootInfo) == 0, (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw ArchiveToolError.unsafeArchiveEntry(root.lastPathComponent)
        }
        return try auditDirectory(root, relativePrefix: "", device: rootInfo.st_dev, depth: 0)
    }

    private static func auditDirectory(_ url: URL, relativePrefix: String, device: dev_t, depth: Int) throws -> Int {
        guard depth <= 64 else { throw ArchiveToolError.unsafeArchiveEntry(relativePrefix) }
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
        var fileCount = 0
        for name in names {
            try Task.checkCancellation()
            let child = url.appending(path: name)
            let rel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
            var info = stat()
            guard lstat(child.path, &info) == 0, info.st_dev == device else {
                throw ArchiveToolError.unsafeArchiveEntry(rel)
            }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                guard info.st_nlink == 1 else { throw ArchiveToolError.unsafeArchiveEntry(rel) }
                fileCount += 1
            case S_IFDIR:
                fileCount += try auditDirectory(child, relativePrefix: rel, device: device, depth: depth + 1)
            default:
                throw ArchiveToolError.unsafeArchiveEntry(rel)
            }
        }
        return fileCount
    }

    static func archiveStem(for url: URL) -> String {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        for compound in [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"] {
            if lower.hasSuffix(compound) {
                let stem = String(name.dropLast(compound.count))
                return stem.isEmpty ? "Extracted" : stem
            }
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? "Extracted" : stem
    }

    private static func isWrongPassword(_ output: String) -> Bool {
        let lower = output.lowercased()
        return lower.contains("wrong password") || lower.contains("can not open encrypted archive")
    }

    private static func sanitizeError(_ text: String, password: String?) -> String {
        guard let password, !password.isEmpty else { return text }
        return text.replacingOccurrences(of: password, with: "••••")
    }
}
