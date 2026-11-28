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
    public let xmlString: String?
    public let jsonString: String
    public let binaryData: Data?
    public let plistIncompatibilityPath: String?

    public var supportsPlistOutput: Bool {
        xmlString != nil && binaryData != nil
    }

    public init(
        detectedFormat: PlistInputFormat,
        xmlString: String?,
        jsonString: String,
        binaryData: Data?,
        plistIncompatibilityPath: String? = nil
    ) {
        self.detectedFormat = detectedFormat
        self.xmlString = xmlString
        self.jsonString = jsonString
        self.binaryData = binaryData
        self.plistIncompatibilityPath = plistIncompatibilityPath
    }
}

public enum PlistToolError: Error, Equatable, LocalizedError {
    case emptyInput
    case nullValueNotSupported(String)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            coreLocalized("Provide a property list or JSON document.")
        case .nullValueNotSupported(let path):
            coreLocalized("Property lists cannot store null (found at \(path)). Export as JSON or remove null values.")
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

        if data.starts(with: Data("bplist00".utf8)) {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            detectedFormat = .binary
        } else if looksLikeXML(data) {
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            detectedFormat = .xml
        } else if let jsonObject = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            object = jsonObject
            detectedFormat = .json
        } else {
            var plistFormat: PropertyListSerialization.PropertyListFormat = .openStep
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: &plistFormat)
            switch plistFormat {
            case .binary: detectedFormat = .binary
            case .xml: detectedFormat = .xml
            case .openStep: detectedFormat = .openStep
            @unknown default: detectedFormat = .openStep
            }
        }

        let jsonReady = normalizeForJSON(object)
        let jsonData = try JSONSerialization.data(
            withJSONObject: jsonReady,
            options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]
        )
        guard let jsonString = String(data: jsonData, encoding: .utf8) else {
            throw PlistToolError.encodingFailed
        }

        if let nullPath = findFirstNullPath(object, path: "$") {
            return PlistConversionResult(
                detectedFormat: detectedFormat,
                xmlString: nil,
                jsonString: jsonString,
                binaryData: nil,
                plistIncompatibilityPath: nullPath
            )
        }

        let xmlData = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
        let binaryData = try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
        guard let xmlString = String(data: xmlData, encoding: .utf8) else {
            throw PlistToolError.encodingFailed
        }

        return PlistConversionResult(
            detectedFormat: detectedFormat,
            xmlString: xmlString,
            jsonString: jsonString,
            binaryData: binaryData,
            plistIncompatibilityPath: nil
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

        let payload: Data
        switch format {
        case .json:
            payload = Data(result.jsonString.utf8)
        case .xml:
            guard let xml = result.xmlString else {
                throw PlistToolError.nullValueNotSupported(result.plistIncompatibilityPath ?? "$")
            }
            payload = Data(xml.utf8)
        case .binary:
            guard let binary = result.binaryData else {
                throw PlistToolError.nullValueNotSupported(result.plistIncompatibilityPath ?? "$")
            }
            payload = binary
        }

        return try output.writeNewFile(for: "dev.plist", preferredName: preferredName) { destination in
            try payload.write(to: destination, options: .atomic)
        }
    }

    private static func looksLikeXML(_ data: Data) -> Bool {
        let prefix = String(decoding: data.prefix(64), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.hasPrefix("<?xml") || prefix.hasPrefix("<!DOCTYPE plist") || prefix.hasPrefix("<plist")
    }

    private static func findFirstNullPath(_ value: Any, path: String) -> String? {
        switch value {
        case is NSNull:
            return path
        case let dict as [String: Any]:
            for key in dict.keys.sorted() {
                if let found = findFirstNullPath(dict[key]!, path: "\(path).\(key)") {
                    return found
                }
            }
            return nil
        case let array as [Any]:
            for (index, element) in array.enumerated() {
                if let found = findFirstNullPath(element, path: "\(path)[\(index)]") {
                    return found
                }
            }
            return nil
        default:
            return nil
        }
    }

    private static func normalizeForJSON(_ value: Any) -> Any {
        switch value {
        case is NSNull:
            return NSNull()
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
}
