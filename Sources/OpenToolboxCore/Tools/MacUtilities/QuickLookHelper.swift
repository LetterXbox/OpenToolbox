import Foundation

public enum QuickLookThumbnailSize: Int, CaseIterable, Identifiable, Sendable {
    case small = 256
    case medium = 512
    case large = 1024
    case extraLarge = 2048

    public var id: Int { rawValue }
    public var title: String { "\(rawValue) px" }
}

public enum QuickLookHelperError: Error, Equatable, LocalizedError {
    case fileNotFound(String)
    case noThumbnailGenerated(String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let name):
            coreLocalized("“\(name)” could not be found.")
        case .noThumbnailGenerated(let name):
            coreLocalized("Quick Look did not produce a thumbnail for “\(name)”.")
        }
    }
}

public enum QuickLookHelper {
    private static let qlmanage = "/usr/bin/qlmanage"

    @MainActor
    public static func resetGenerators() async throws {
        _ = try await MacUtilityCommand.run(qlmanage, arguments: ["-r"])
    }

    @MainActor
    public static func resetThumbnailCache() async throws {
        _ = try await MacUtilityCommand.run(qlmanage, arguments: ["-r", "cache"])
    }

    @MainActor
    public static func renderThumbnail(
        for source: URL,
        size: QuickLookThumbnailSize,
        output: OutputDirectory
    ) async throws -> URL {
        let standardized = source.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else {
            throw QuickLookHelperError.fileNotFound(standardized.lastPathComponent)
        }

        let staging = FileManager.default.temporaryDirectory
            .appending(path: "OpenToolbox-QL-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }

        _ = try await MacUtilityCommand.run(
            qlmanage,
            arguments: ["-t", "-s", String(size.rawValue), "-o", staging.path, standardized.path]
        )

        let produced = try FileManager.default.contentsOfDirectory(
            at: staging,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: []
        )
        .filter { url in
            guard url.pathExtension.lowercased() == "png" else { return false }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true
        }

        guard let renderedPNG = produced.first else {
            throw QuickLookHelperError.noThumbnailGenerated(standardized.lastPathComponent)
        }

        let baseName = (standardized.lastPathComponent as NSString).deletingPathExtension
        let preferredName = "\(baseName)-thumbnail.png"
        return try output.writeNewFile(for: "mac.quicklook", preferredName: preferredName) { destination in
            try FileManager.default.copyItem(at: renderedPNG, to: destination)
        }
    }
}
