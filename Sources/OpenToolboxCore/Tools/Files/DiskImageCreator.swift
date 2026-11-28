import Foundation

public enum DiskImageFormat: String, CaseIterable, Equatable, Hashable, Identifiable, Sendable {
    case compressed = "UDZO"
    case readOnly = "UDRO"
    case readWrite = "UDRW"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .compressed: coreLocalized("Compressed (UDZO)")
        case .readOnly: coreLocalized("Read-Only (UDRO)")
        case .readWrite: coreLocalized("Read / Write (UDRW)")
        }
    }
}

public enum DiskImageError: Error, Equatable, LocalizedError {
    case sourceNotDirectory(String)
    case emptyVolumeName
    case emptyPassphrase
    case passphraseContainsNull

    public var errorDescription: String? {
        switch self {
        case .sourceNotDirectory(let path):
            coreLocalized("“\(path)” is not a folder.")
        case .emptyVolumeName:
            coreLocalized("Enter a volume name for the disk image.")
        case .emptyPassphrase:
            coreLocalized("Enter a password for AES-256 encryption.")
        case .passphraseContainsNull:
            coreLocalized("The encryption password cannot contain null characters.")
        }
    }
}

public enum DiskImageCreator {
    private static let hdiutil = "/usr/bin/hdiutil"

    public static func sanitizedVolumeName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DiskImageError.emptyVolumeName }
        let cleaned = String(trimmed.unicodeScalars.map { scalar -> Character in
            if scalar == "/" || scalar == ":" || CharacterSet.controlCharacters.contains(scalar) {
                return "-"
            }
            return Character(scalar)
        }).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else {
            throw DiskImageError.emptyVolumeName
        }
        return cleaned
    }

    static func buildArguments(
        sourceFolder: URL,
        volumeName: String,
        format: DiskImageFormat,
        encrypted: Bool,
        destination: URL
    ) -> [String] {
        var args = [
            "create",
            "-volname", volumeName,
            "-srcfolder", sourceFolder.path,
            "-format", format.rawValue,
        ]
        if encrypted {
            args.append(contentsOf: ["-encryption", "AES-256", "-stdinpass"])
        }
        args.append(destination.path)
        return args
    }

    static func stdinPayload(passphrase: String?) throws -> Data? {
        guard let passphrase else { return nil }
        guard !passphrase.isEmpty else { throw DiskImageError.emptyPassphrase }
        guard !passphrase.unicodeScalars.contains("\0") else { throw DiskImageError.passphraseContainsNull }
        var data = Data(passphrase.utf8)
        data.append(0)
        return data
    }

    @MainActor
    public static func create(
        from sourceFolder: URL,
        volumeName: String,
        format: DiskImageFormat,
        passphrase: String? = nil,
        output: OutputDirectory
    ) async throws -> URL {
        let standardized = sourceFolder.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw DiskImageError.sourceNotDirectory(standardized.path)
        }

        let safeVolumeName = try sanitizedVolumeName(volumeName)
        let stdinData = try stdinPayload(passphrase: passphrase)
        let preferredFileName = "\(safeVolumeName).dmg"

        return try await output.writeNewFile(for: "files.disk-image", preferredName: preferredFileName) { destination in
            let args = buildArguments(
                sourceFolder: standardized,
                volumeName: safeVolumeName,
                format: format,
                encrypted: stdinData != nil,
                destination: destination
            )
            _ = try await MacUtilityCommand.run(hdiutil, arguments: args, standardInput: stdinData)
        }
    }
}
