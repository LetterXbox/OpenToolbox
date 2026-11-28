import AppKit
import Foundation
import UniformTypeIdentifiers

public struct ClipboardRepresentation: Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let itemIndex: Int
    public let typeIdentifier: String
    public let displayName: String
    public let byteCount: Int
    public let textPreview: String?
    public let hexPreview: String
    public let isTruncated: Bool
    public let isImage: Bool

    public init(
        itemIndex: Int,
        typeIdentifier: String,
        displayName: String,
        byteCount: Int,
        textPreview: String?,
        hexPreview: String,
        isTruncated: Bool,
        isImage: Bool
    ) {
        self.id = "\(itemIndex)-\(typeIdentifier)"
        self.itemIndex = itemIndex
        self.typeIdentifier = typeIdentifier
        self.displayName = displayName
        self.byteCount = byteCount
        self.textPreview = textPreview
        self.hexPreview = hexPreview
        self.isTruncated = isTruncated
        self.isImage = isImage
    }
}

public struct ClipboardSnapshot: Equatable, Sendable {
    public let changeCount: Int
    public let itemCount: Int
    public let representations: [ClipboardRepresentation]
    public let plainText: String?

    public init(
        changeCount: Int,
        itemCount: Int,
        representations: [ClipboardRepresentation],
        plainText: String?
    ) {
        self.changeCount = changeCount
        self.itemCount = itemCount
        self.representations = representations
        self.plainText = plainText
    }
}

public enum ClipboardInspector {
    public static let maxTextPreviewBytes = 64 * 1024
    public static let maxHexPreviewBytes = 4 * 1024

    @MainActor
    public static func capture(from pasteboard: NSPasteboard = .general) -> ClipboardSnapshot {
        let items = pasteboard.pasteboardItems ?? []
        var representations: [ClipboardRepresentation] = []

        for (index, item) in items.enumerated() {
            for type in item.types {
                let data = item.data(forType: type) ?? Data()
                let uti = UTType(type.rawValue)
                let displayName = uti?.localizedDescription ?? type.rawValue
                let isImage = uti?.conforms(to: .image) ?? false
                let preview = buildPreview(for: data, isImage: isImage)
                representations.append(ClipboardRepresentation(
                    itemIndex: index,
                    typeIdentifier: type.rawValue,
                    displayName: displayName,
                    byteCount: data.count,
                    textPreview: preview.text,
                    hexPreview: preview.hex,
                    isTruncated: preview.truncated,
                    isImage: isImage
                ))
            }
        }

        return ClipboardSnapshot(
            changeCount: pasteboard.changeCount,
            itemCount: items.count,
            representations: representations,
            plainText: pasteboard.string(forType: .string)
        )
    }

    @MainActor
    public static func image(
        for representation: ClipboardRepresentation,
        from pasteboard: NSPasteboard = .general
    ) -> CGImage? {
        guard representation.isImage,
              let items = pasteboard.pasteboardItems,
              representation.itemIndex < items.count,
              let data = items[representation.itemIndex].data(forType: NSPasteboard.PasteboardType(representation.typeIdentifier)),
              let nsImage = NSImage(data: data)
        else { return nil }
        return nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    @MainActor
    public static func stripFormattingToPlainText(on pasteboard: NSPasteboard = .general) -> Bool {
        guard let plain = pasteboard.string(forType: .string) else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(plain, forType: .string)
    }

    @MainActor
    public static func clear(on pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
    }

    static func buildPreview(
        for data: Data,
        isImage: Bool
    ) -> (text: String?, hex: String, truncated: Bool) {
        let hexSample = data.prefix(maxHexPreviewBytes)
        let hex = formatHexDump(hexSample)
        let hexTruncated = data.count > maxHexPreviewBytes

        guard !isImage else {
            return (nil, hex, hexTruncated)
        }

        let textSlice = data.prefix(maxTextPreviewBytes)
        let textTruncated = data.count > maxTextPreviewBytes

        if data.starts(with: Data("bplist00".utf8)),
           let converted = try? PlistTool.convert(data)
        {
            let text = converted.xmlString
            if text.utf8.count > maxTextPreviewBytes {
                return (String(text.prefix(maxTextPreviewBytes)), hex, true)
            }
            return (text, hex, false)
        }

        if let decoded = String(data: textSlice, encoding: .utf8), isMostlyPrintable(decoded) {
            return (decoded, hex, textTruncated)
        }
        return (nil, hex, hexTruncated)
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
