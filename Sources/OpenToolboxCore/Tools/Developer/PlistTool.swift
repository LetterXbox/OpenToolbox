import Foundation

public enum PlistInputFormat: String, Equatable, Hashable, Sendable {
    case binary
    case xml
    case openStep
    case json

    public var localizedTitle: String {
        switch self {
        case .binary: coreLocalized("Binary Property List")
        case .xml: coreLocalized("XML Property List")
        case .openStep: coreLocalized("OpenStep Property List")
        case .json: coreLocalized("JSON")
        }
    }
}

public enum PlistExportFormat: String, CaseIterable, Equatable, Hashable, Identifiable, Sendable {
    case xml
    case json
    case binary

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .xml: coreLocalized("XML (.plist)")
        case .json: coreLocalized("JSON (.json)")
        case .binary: coreLocalized("Binary (.plist)")
        }
    }

    public var fileExtension: String {
        switch self {
        case .xml, .binary: "plist"
        case .json: "json"
        }
    }
}

public struct PlistConversionResult: Equatable, Sendable {
    public let detectedFormat: PlistInputFormat
    public let xmlString: String
    public let jsonString: String
    public let binaryData: Data

    public init(
        detectedFormat: PlistInputFormat,
        xmlString: String,
        jsonString: String,
        binaryData: Data
    ) {
        self.detectedFormat = detectedFormat
        self.xmlString = xmlString
        self.jsonString = jsonString
        self.binaryData = binaryData
    }
}

public enum PlistToolError: Error, Equatable, LocalizedError {
    case emptyInput
    case unsupportedRootType
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            coreLocalized("Provide a property list or JSON document.")
        case .unsupportedRootType:
            coreLocalized("The document does not contain a valid property list value.")
        case .encodingFailed:
            coreLocalized("Could not encode the converted output.")
        }
    }
}

public enum PlistTool {
    public static func convert(_ data: Data) throws -> PlistConversionResult {
        guard !data.isEmpty else { throw PlistToolError.emptyInput }

        let object: Any
        let detectedFormat: PlistInputFormat

        var plistFormat: PropertyListSerialization.PropertyListFormat = .xml
        if let parsedPlist = try? PropertyListSerialization.propertyList(
            from: data, options: [], format: &plistFormat
        ) {
            object = parsedPlist
            switch plistFormat {
            case .binary: detectedFormat = .binary
            case .xml: detectedFormat = .xml
            case .openStep: detectedFormat = .openStep
            @unknown default: detectedFormat = .xml
            }
        } else {
            let jsonObject = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            object = stripNullsForPlist(jsonObject)
            detectedFormat = .json
        }

        let xmlData = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
        let binaryData = try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
        guard let xmlString = String(data: xmlData, encoding: .utf8) else {
            throw PlistToolError.encodingFailed
        }

        let jsonReady = normalizeForJSON(object)
        let jsonData = try JSONSerialization.data(
            withJSONObject: jsonReady,
            options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]
        )
        guard let jsonString = String(data: jsonData, encoding: .utf8) else {
            throw PlistToolError.encodingFailed
        }

        return PlistConversionResult(
            detectedFormat: detectedFormat,
            xmlString: xmlString,
            jsonString: jsonString,
            binaryData: binaryData
        )
    }

    public static func export(
        _ result: PlistConversionResult,
        as format: PlistExportFormat,
        preferredBaseName: String,
        output: OutputDirectory
    ) throws -> URL {
        let base = preferredBaseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = base.isEmpty ? "converted" : base
        let preferredName = "\(stem).\(format.fileExtension)"
        let payload: Data = switch format {
        case .xml: Data(result.xmlString.utf8)
        case .json: Data(result.jsonString.utf8)
        case .binary: result.binaryData
        }
        return try output.writeNewFile(for: "dev.plist", preferredName: preferredName) { destination in
            try payload.write(to: destination, options: .atomic)
        }
    }

    private static func normalizeForJSON(_ value: Any) -> Any {
        switch value {
        case let dict as [String: Any]:
            var out: [String: Any] = [:]
            for (k, v) in dict {
                out[k] = normalizeForJSON(v)
            }
            return out
        case let array as [Any]:
            return array.map(normalizeForJSON)
        case let date as Date:
            return ISO8601DateFormatter().string(from: date)
        case let data as Data:
            return data.base64EncodedString()
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number
            }
            let double = number.doubleValue
            if !double.isFinite {
                return String(double)
            }
            return number
        case let string as String:
            return string
        default:
            return String(describing: value)
        }
    }

    private static func stripNullsForPlist(_ value: Any) -> Any {
        switch value {
        case is NSNull:
            return ""
        case let dict as [String: Any]:
            var out: [String: Any] = [:]
            for (k, v) in dict where !(v is NSNull) {
                out[k] = stripNullsForPlist(v)
            }
            return out
        case let array as [Any]:
            return array.compactMap { $0 is NSNull ? nil : stripNullsForPlist($0) }
        default:
            return value
        }
    }
}
