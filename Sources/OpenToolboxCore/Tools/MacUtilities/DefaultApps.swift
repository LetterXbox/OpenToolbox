import AppKit
import Foundation
import UniformTypeIdentifiers

public enum DefaultAppTarget: Equatable, Hashable, Sendable {
    case fileExtension(String)
    case urlScheme(String)

    private static let nonHierarchicalSchemes: Set<String> = [
        "mailto", "tel", "sms", "facetime", "facetime-audio", "magnet", "urn", "data", "geo", "about",
    ]

    public var displayLabel: String {
        switch self {
        case .fileExtension(let ext): ".\(ext)"
        case .urlScheme(let scheme):
            Self.nonHierarchicalSchemes.contains(scheme.lowercased()) ? "\(scheme):" : "\(scheme)://"
        }
    }
}

public struct DefaultAppPreset: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let titleKey: String
    public let target: DefaultAppTarget

    public var localizedTitle: String { coreLocalized(dynamicKey: titleKey) }

    public init(titleKey: String, target: DefaultAppTarget) {
        self.id = target.displayLabel
        self.titleKey = titleKey
        self.target = target
    }
}

public struct DefaultAppCandidate: Equatable, Hashable, Identifiable, Sendable {
    public let url: URL
    public let name: String
    public let bundleIdentifier: String?
    public let version: String?

    public var id: URL { url }

    public init(url: URL, name: String, bundleIdentifier: String?, version: String?) {
        self.url = url
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
    }
}

public struct DefaultAppInspection: Equatable, Sendable {
    public let target: DefaultAppTarget
    public let contentTypeIdentifier: String?
    public let currentDefault: DefaultAppCandidate?
    public let candidates: [DefaultAppCandidate]

    public init(
        target: DefaultAppTarget,
        contentTypeIdentifier: String?,
        currentDefault: DefaultAppCandidate?,
        candidates: [DefaultAppCandidate]
    ) {
        self.target = target
        self.contentTypeIdentifier = contentTypeIdentifier
        self.currentDefault = currentDefault
        self.candidates = candidates
    }
}

public enum DefaultAppsError: Error, Equatable, LocalizedError {
    case invalidExtension(String)
    case invalidScheme(String)
    case unknownFileType(String)
    case notAnApplication(String)

    public var errorDescription: String? {
        switch self {
        case .invalidExtension(let value):
            coreLocalized("“\(value)” is not a valid file extension.")
        case .invalidScheme(let value):
            coreLocalized("“\(value)” is not a valid URL scheme.")
        case .unknownFileType(let ext):
            coreLocalized("macOS could not resolve a file type for .\(ext).")
        case .notAnApplication(let name):
            coreLocalized("“\(name)” is not a macOS application.")
        }
    }
}

public enum DefaultApps {
    public static let commonFileTypes: [DefaultAppPreset] = [
        DefaultAppPreset(titleKey: "Markdown", target: .fileExtension("md")),
        DefaultAppPreset(titleKey: "Plain Text", target: .fileExtension("txt")),
        DefaultAppPreset(titleKey: "JSON", target: .fileExtension("json")),
        DefaultAppPreset(titleKey: "YAML", target: .fileExtension("yaml")),
        DefaultAppPreset(titleKey: "HTML", target: .fileExtension("html")),
        DefaultAppPreset(titleKey: "CSV", target: .fileExtension("csv")),
        DefaultAppPreset(titleKey: "PDF", target: .fileExtension("pdf")),
        DefaultAppPreset(titleKey: "PNG Image", target: .fileExtension("png")),
        DefaultAppPreset(titleKey: "JPEG Image", target: .fileExtension("jpg")),
        DefaultAppPreset(titleKey: "MP4 Video", target: .fileExtension("mp4")),
        DefaultAppPreset(titleKey: "MKV Video", target: .fileExtension("mkv")),
        DefaultAppPreset(titleKey: "MP3 Audio", target: .fileExtension("mp3")),
        DefaultAppPreset(titleKey: "ZIP Archive", target: .fileExtension("zip")),
    ]

    public static let commonURLSchemes: [DefaultAppPreset] = [
        DefaultAppPreset(titleKey: "Web (HTTP)", target: .urlScheme("http")),
        DefaultAppPreset(titleKey: "Web (HTTPS)", target: .urlScheme("https")),
        DefaultAppPreset(titleKey: "Email", target: .urlScheme("mailto")),
        DefaultAppPreset(titleKey: "SSH", target: .urlScheme("ssh")),
        DefaultAppPreset(titleKey: "Telephone", target: .urlScheme("tel")),
        DefaultAppPreset(titleKey: "FTP", target: .urlScheme("ftp")),
        DefaultAppPreset(titleKey: "SFTP", target: .urlScheme("sftp")),
        DefaultAppPreset(titleKey: "Magnet Links", target: .urlScheme("magnet")),
    ]

    public static func normalizeExtension(_ raw: String) throws -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix(".") {
            trimmed.removeFirst()
        }
        let lowercased = trimmed.lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "+-_"))
        guard !lowercased.isEmpty,
              lowercased.count <= 32,
              lowercased.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) })
        else {
            throw DefaultAppsError.invalidExtension(raw)
        }
        return lowercased
    }

    public static func normalizeScheme(_ raw: String) throws -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: "://") {
            trimmed = String(trimmed[..<range.lowerBound])
        } else if trimmed.hasSuffix(":") {
            trimmed.removeLast()
        }
        let lowercased = trimmed.lowercased()
        guard let first = lowercased.unicodeScalars.first,
              first.isASCII,
              CharacterSet.letters.contains(first),
              lowercased.count <= 64
        else {
            throw DefaultAppsError.invalidScheme(raw)
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "+.-"))
        guard lowercased.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) }) else {
            throw DefaultAppsError.invalidScheme(raw)
        }
        return lowercased
    }

    @MainActor
    public static func inspect(_ target: DefaultAppTarget) throws -> DefaultAppInspection {
        let workspace = NSWorkspace.shared
        switch target {
        case .fileExtension(let rawExt):
            let ext = try normalizeExtension(rawExt)
            guard let contentType = UTType(filenameExtension: ext) else {
                throw DefaultAppsError.unknownFileType(ext)
            }
            let currentURL = workspace.urlForApplication(toOpen: contentType)?.standardizedFileURL
            let candidateURLs = workspace.urlsForApplications(toOpen: contentType)
            return buildInspection(
                target: .fileExtension(ext),
                contentTypeIdentifier: contentType.identifier,
                currentURL: currentURL,
                candidateURLs: candidateURLs
            )

        case .urlScheme(let rawScheme):
            let scheme = try normalizeScheme(rawScheme)
            guard let probeURL = URL(string: "\(scheme):") else {
                throw DefaultAppsError.invalidScheme(rawScheme)
            }
            let currentURL = workspace.urlForApplication(toOpen: probeURL)?.standardizedFileURL
            let candidateURLs = workspace.urlsForApplications(toOpen: probeURL)
            return buildInspection(
                target: .urlScheme(scheme),
                contentTypeIdentifier: nil,
                currentURL: currentURL,
                candidateURLs: candidateURLs
            )
        }
    }

    @MainActor
    public static func setDefault(applicationURL: URL, for target: DefaultAppTarget) async throws {
        let standardized = applicationURL.standardizedFileURL
        guard standardized.pathExtension.lowercased() == "app",
              Bundle(url: standardized) != nil
        else {
            throw DefaultAppsError.notAnApplication(standardized.lastPathComponent)
        }

        let workspace = NSWorkspace.shared
        switch target {
        case .fileExtension(let rawExt):
            let ext = try normalizeExtension(rawExt)
            guard let contentType = UTType(filenameExtension: ext) else {
                throw DefaultAppsError.unknownFileType(ext)
            }
            try await workspace.setDefaultApplication(at: standardized, toOpen: contentType)

        case .urlScheme(let rawScheme):
            let scheme = try normalizeScheme(rawScheme)
            try await workspace.setDefaultApplication(at: standardized, toOpenURLsWithScheme: scheme)
        }
    }

    public static func candidate(for url: URL) -> DefaultAppCandidate {
        let standardized = url.standardizedFileURL
        let bundle = Bundle(url: standardized)
        let name = FileManager.default.displayName(atPath: standardized.path)
        let version = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return DefaultAppCandidate(
            url: standardized,
            name: name,
            bundleIdentifier: bundle?.bundleIdentifier,
            version: version
        )
    }

    private static func buildInspection(
        target: DefaultAppTarget,
        contentTypeIdentifier: String?,
        currentURL: URL?,
        candidateURLs: [URL]
    ) -> DefaultAppInspection {
        var seen: Set<URL> = []
        var allURLs: [URL] = []
        if let currentURL, seen.insert(currentURL).inserted {
            allURLs.append(currentURL)
        }
        for url in candidateURLs.map(\.standardizedFileURL) where seen.insert(url).inserted {
            allURLs.append(url)
        }

        let currentCandidate = currentURL.map(candidate(for:))
        let candidates = allURLs.map(candidate(for:)).sorted { lhs, rhs in
            if lhs.url == currentURL { return true }
            if rhs.url == currentURL { return false }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        return DefaultAppInspection(
            target: target,
            contentTypeIdentifier: contentTypeIdentifier,
            currentDefault: currentCandidate,
            candidates: candidates
        )
    }
}
