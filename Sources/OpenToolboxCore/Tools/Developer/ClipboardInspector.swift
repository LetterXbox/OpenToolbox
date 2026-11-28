import AppKit
import Foundation
import UniformTypeIdentifiers

public struct ClipboardTypeEntry: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let itemIndex: Int
    public let typeIdentifier: String
    public let displayName: String
    public let isImage: Bool

    public init(
        itemIndex: Int,
        typeIdentifier: String,
        displayName: String,
        isImage: Bool
    ) {
        self.id = "\(itemIndex)-\(typeIdentifier)"
        self.itemIndex = itemIndex
        self.typeIdentifier = typeIdentifier
        self.displayName = displayName
        self.isImage = isImage
    }
}

public struct ClipboardSnapshot: Equatable, Sendable {
    public let changeCount: Int
    public let itemCount: Int
    public let entries: [ClipboardTypeEntry]
    public let hasPlainText: Bool

    public init(
        changeCount: Int,
        itemCount: Int,
        entries: [ClipboardTypeEntry],
        hasPlainText: Bool
    ) {
        self.changeCount = changeCount
        self.itemCount = itemCount
        self.entries = entries
        self.hasPlainText = hasPlainText
    }
}

public struct ClipboardPayloadPreview: Equatable, Sendable {
    public let byteCount: Int
    public let textPreview: String?
    public let hexPreview: String
    public let isTruncated: Bool

    public init(
        byteCount: Int,
        textPreview: String?,
        hexPreview: String,
        isTruncated: Bool
    ) {
        self.byteCount = byteCount
        self.textPreview = textPreview
        self.hexPreview = hexPreview
        self.isTruncated = isTruncated
    }
}

public enum ClipboardPreviewLoadResult {
    case loaded(preview: ClipboardPayloadPreview, image: CGImage?)
    case clipboardChanged
    case unavailable
}

public enum ClipboardMutationResult: Equatable, Sendable {
    case succeeded
    case clipboardChanged
    case noPlainText
}

public enum ClipboardInspector {
    public static let maxTextPreviewBytes = 64 * 1024
    public static let maxHexPreviewBytes = 4 * 1024
    public static let maxPlistPreviewBytes = 256 * 1024

    @MainActor
    public static func capture(from pasteboard: NSPasteboard = .general) -> ClipboardSnapshot {
        let changeCount = pasteboard.changeCount
        let items = pasteboard.pasteboardItems ?? []
        var entries: [ClipboardTypeEntry] = []
        var hasPlainText = false

        for (index, item) in items.enumerated() {
            for type in item.types {
                if type == .string { hasPlainText = true }
                let uti = UTType(type.rawValue)
                let displayName = uti?.localizedDescription ?? type.rawValue
                let isImage = uti?.conforms(to: .image) ?? false
                entries.append(ClipboardTypeEntry(
                    itemIndex: index,
                    typeIdentifier: type.rawValue,
                    displayName: displayName,
                    isImage: isImage
                ))
            }
        }

        return ClipboardSnapshot(
            changeCount: changeCount,
            itemCount: items.count,
            entries: entries,
            hasPlainText: hasPlainText
        )
    }

    @MainActor
    public static func loadPreview(
        for entry: ClipboardTypeEntry,
        expectedChangeCount: Int,
        from pasteboard: NSPasteboard = .general
    ) -> ClipboardPreviewLoadResult {
        guard pasteboard.changeCount == expectedChangeCount else {
            return .clipboardChanged
        }
        guard let items = pasteboard.pasteboardItems, items.indices.contains(entry.itemIndex) else {
            return .unavailable
        }
        let type = NSPasteboard.PasteboardType(entry.typeIdentifier)
        guard let data = items[entry.itemIndex].data(forType: type) else {
            return .unavailable
        }
        guard pasteboard.changeCount == expectedChangeCount else {
            return .clipboardChanged
        }
        let preview = buildPreview(for: data, isImage: entry.isImage)
        var image: CGImage?
        if entry.isImage, let nsImage = NSImage(data: data) {
            image = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return .loaded(preview: preview, image: image)
    }

    @MainActor
    public static func stripFormattingToPlainText(
        expectedChangeCount: Int,
        on pasteboard: NSPasteboard = .general
    ) -> ClipboardMutationResult {
        guard pasteboard.changeCount == expectedChangeCount else {
            return .clipboardChanged
        }
        guard let plain = pasteboard.string(forType: .string) else {
            return .noPlainText
        }
        guard pasteboard.changeCount == expectedChangeCount else {
            return .clipboardChanged
        }
        pasteboard.clearContents()
        return pasteboard.setString(plain, forType: .string) ? .succeeded : .noPlainText
    }

    @MainActor
    public static func clear(
        expectedChangeCount: Int,
        on pasteboard: NSPasteboard = .general
    ) -> ClipboardMutationResult {
        guard pasteboard.changeCount == expectedChangeCount else {
            return .clipboardChanged
        }
        pasteboard.clearContents()
        return .succeeded
    }

    static func buildPreview(for data: Data, isImage: Bool) -> ClipboardPayloadPreview {
        let hexSample = data.prefix(maxHexPreviewBytes)
        let hex = formatHexDump(hexSample)
        let hexTruncated = data.count > maxHexPreviewBytes

        guard !isImage else {
            return ClipboardPayloadPreview(
                byteCount: data.count,
                textPreview: nil,
                hexPreview: hex,
                isTruncated: hexTruncated
            )
        }

        if data.starts(with: Data("bplist00".utf8)) {
            if data.count <= maxPlistPreviewBytes,
               let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
               let xmlData = try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0),
               let xmlString = String(data: xmlData, encoding: .utf8)
            {
                if xmlString.utf8.count > maxTextPreviewBytes {
                    let truncated = String(decoding: Data(xmlString.utf8.prefix(maxTextPreviewBytes)), as: UTF8.self)
                    return ClipboardPayloadPreview(
                        byteCount: data.count,
                        textPreview: truncated,
                        hexPreview: hex,
                        isTruncated: true
                    )
                }
                return ClipboardPayloadPreview(
                    byteCount: data.count,
                    textPreview: xmlString,
                    hexPreview: hex,
                    isTruncated: false
                )
            }
            return ClipboardPayloadPreview(
                byteCount: data.count,
                textPreview: nil,
                hexPreview: hex,
                isTruncated: true
            )
        }

        let textSlice = data.prefix(maxTextPreviewBytes)
        let textTruncated = data.count > maxTextPreviewBytes
        if let decoded = String(data: textSlice, encoding: .utf8), isMostlyPrintable(decoded) {
            return ClipboardPayloadPreview(
                byteCount: data.count,
                textPreview: decoded,
                hexPreview: hex,
                isTruncated: textTruncated
            )
        }
        return ClipboardPayloadPreview(
            byteCount: data.count,
            textPreview: nil,
            hexPreview: hex,
            isTruncated: hexTruncated
        )
    }

    static func formatHexDump(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        let bytes = Array(data)
        var lines: [String] = []
        let rowWidth = 16
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + rowWidth, bytes.count)
            let chunk = bytes[offset..<end]
            let hexPart = chunk.map { String(format: "%02x", $0) }.joined(separator: " ")
            let paddedHex = hexPart.padding(toLength: rowWidth * 3 - 1, withPad: " ", startingAt: 0)
            let asciiPart = String(chunk.map { byte -> Character in
                (0x20...0x7E).contains(byte) ? Character(UnicodeScalar(byte)) : "."
            })
            lines.append(String(format: "%04x  %@  %@", offset, paddedHex, asciiPart))
            offset += rowWidth
        }
        return lines.joined(separator: "\n")
    }

    private static func isMostlyPrintable(_ text: String) -> Bool {
        guard !text.isEmpty else { return true }
        var controlCount = 0
        var total = 0
        for scalar in text.unicodeScalars {
            total += 1
            if CharacterSet.controlCharacters.contains(scalar)
                && scalar != "\n" && scalar != "\r" && scalar != "\t"
            {
                controlCount += 1
            }
        }
        return controlCount * 20 <= total
    }
}
