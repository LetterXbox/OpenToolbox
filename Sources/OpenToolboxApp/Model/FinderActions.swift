import AppKit
import Observation
import UniformTypeIdentifiers

enum FinderAction: String, CaseIterable, Identifiable {
    case zip, sevenZip, options, extract

    var id: String { rawValue }

    var title: String {
        switch self {
        case .zip: L("Compress to ZIP")
        case .sevenZip: L("Compress to 7z")
        case .options: L("Compress with Options…")
        case .extract: L("Extract Archives")
        }
    }

    var inputTypes: [String] {
        if self != .extract { return ["public.item"] }
        return Set(Self.archiveExtensions.compactMap { UTType(filenameExtension: $0)?.identifier }).sorted()
    }

    static let archiveExtensions: Set<String> = ["zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "xz", "txz", "iso"]

    var filename: String { "OpenToolbox-\(rawValue).workflow" }

    var service: [String: Any] {
        [
            "NSMenuItem": ["default": L("OpenToolbox — \(title)")],
            "NSMessage": "runWorkflowAsService",
            "NSRequiredContext": ["NSApplicationIdentifier": "com.apple.finder"],
            "NSSendFileTypes": inputTypes,
            "NSIconName": "NSActionTemplate",
            "NSBackgroundColorName": "background",
        ]
    }

    func workflow(application: URL = Bundle.main.bundleURL) -> [String: Any] {
        let path = application.path.replacingOccurrences(of: "'", with: "'\\''")
        let parameters: [String: Any] = [
            "CheckedForUserDefaultShell": true, "shell": "/bin/sh", "inputMethod": 1,
            "COMMAND_STRING": "exec /usr/bin/open -n -a '\(path)' --args --finder-action \(rawValue) \"$@\"",
        ]
        let strings: [String: Any] = ["Container": "List", "Types": ["com.apple.cocoa.string"]]
        let action: [String: Any] = [
            "AMAccepts": strings, "AMProvides": strings, "AMActionVersion": "2.0.3",
            "AMApplication": ["Automator"], "AMParameterProperties": [String: String](),
            "AMName": "Run Shell Script", "ActionBundlePath": "/System/Library/Automator/Run Shell Script.action",
            "ActionName": "Run Shell Script", "ActionParameters": parameters,
            "BundleIdentifier": "com.apple.RunShellScript", "Class Name": "RunShellScriptAction",
            "UUID": UUID().uuidString, "InputUUID": UUID().uuidString, "OutputUUID": UUID().uuidString,
        ]
        let finder = "com.apple.finder"
        let finderPath = "/System/Library/CoreServices/Finder.app"
        let input = "com.apple.Automator.fileSystemObject"
        let output = "com.apple.Automator.nothing"
        let metadata: [String: Any] = [
            "workflowTypeIdentifier": "com.apple.Automator.servicesMenu",
            "applicationBundleID": finder, "applicationPath": finderPath,
            "applicationBundleIDsByPath": [finderPath: finder], "applicationPaths": [finderPath],
            "serviceApplicationBundleID": finder, "serviceApplicationPath": finderPath,
            "inputTypeIdentifier": input, "serviceInputTypeIdentifier": input,
            "outputTypeIdentifier": output, "serviceOutputTypeIdentifier": output,
            "processesInput": false, "serviceProcessesInput": false, "useAutomaticInputType": false,
            "systemImageName": "NSActionTemplate", "presentationMode": 15,
        ]
        return ["AMApplicationBuild": "523", "AMApplicationVersion": "2.10",
                "AMDocumentVersion": "2", "actions": [["action": action]], "connectors": [String: String](),
                "workflowMetaData": metadata]
    }
}

struct FinderRequest: Equatable {
    let action: FinderAction
    let files: [URL]

    init?(action: FinderAction, files: [URL]) {
        guard !files.isEmpty, files.allSatisfy({ $0.isFileURL && ($0.host ?? "").isEmpty }) else { return nil }
        if action == .extract {
            guard files.allSatisfy({ FinderAction.archiveExtensions.contains($0.pathExtension.lowercased()) }) else { return nil }
        }
        self.action = action
        self.files = files
    }

    init?(arguments: [String]) {
        guard arguments.count > 3, arguments[1] == "--finder-action",
              let action = FinderAction(rawValue: arguments[2]),
              arguments.dropFirst(3).allSatisfy({ $0.hasPrefix("/") }) else { return nil }
        self.init(action: action, files: arguments.dropFirst(3).map { URL(fileURLWithPath: $0) })
    }
}

@MainActor
@Observable
final class FinderActions {
    private let directory: URL
    private let notify: () -> Void
    private let trash: (URL) throws -> Void
    private(set) var installed: Set<FinderAction> = []
    private(set) var error: String?

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Services"),
         trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
         notify: @escaping () -> Void = {
             NSUpdateDynamicServices()
             DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSUpdateDynamicServices() }
         }) {
        self.trash = trash
        self.directory = directory
        self.notify = notify
    }

    func refresh() {
        installed = Set(FinderAction.allCases.filter(owns))
    }

    private func owns(_ action: FinderAction) -> Bool {
        let bundle = directory.appending(path: action.filename)
        let contents = bundle.appending(path: "Contents")
        guard [directory, bundle, contents].allSatisfy({
            (try? $0.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType) == .directory
        }), let data = try? Data(contentsOf: contents.appending(path: "Info.plist")),
           let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return false }
        return info["OpenToolboxAction"] as? String == action.rawValue
    }

    func set(_ action: FinderAction, enabled: Bool) {
        error = nil
        defer { refresh() }
        let manager = FileManager.default
        let destination = directory.appending(path: action.filename)
        do {
            if enabled {
                guard !owns(action) else { return }
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                guard try directory.resourceValues(forKeys: [.fileResourceTypeKey]).fileResourceType == .directory
                else { throw CocoaError(.fileWriteNoPermission) }
                let staging = directory.appending(path: ".\(UUID().uuidString)")
                try manager.createDirectory(at: staging, withIntermediateDirectories: false)
                defer { try? manager.removeItem(at: staging) }
                let contents = staging.appending(path: "Contents")
                try manager.createDirectory(at: contents, withIntermediateDirectories: false)
                let info: [String: Any] = ["OpenToolboxAction": action.rawValue, "NSServices": [action.service]]
                for (name, plist) in [("Info.plist", info), ("document.wflow", action.workflow())] {
                    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                        .write(to: contents.appending(path: name), options: .withoutOverwriting)
                }
                try manager.moveItem(at: staging, to: destination)
            } else {
                guard owns(action) else { return }
                try trash(destination)
            }
            notify()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

extension FinderRequest {
    var commonFolder: URL? { Self.commonFolder(for: files) }

    static func commonFolder(for files: [URL]) -> URL? {
        guard let parent = files.first?.deletingLastPathComponent(),
              files.allSatisfy({ $0.deletingLastPathComponent() == parent }) else { return nil }
        return parent
    }
}
