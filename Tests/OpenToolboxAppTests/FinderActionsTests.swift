import Foundation
import Testing

@testable import OpenToolboxApp
@testable import OpenToolboxCore

@MainActor
struct FinderActionsTests {
    @Test func individualOptInPersistsAndDisablingArchiveRemovesOnlyOwnedActions() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var changes = 0
        func makeActions() -> FinderActions {
            FinderActions(directory: root, trash: { try FileManager.default.removeItem(at: $0) }, notify: { changes += 1 })
        }
        let actions = makeActions()
        let model = AppModel(defaults: defaults, engines: EngineCenter(store: nil), finderActions: actions)
        #expect(model.claimWelcome())
        #expect(!model.claimWelcome())
        let archive = try #require(ToolCatalog.tool("files.archive"))
        model.setEnabled(true, for: archive)
        actions.refresh()
        #expect(actions.installed.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        actions.set(.zip, enabled: true)
        #expect(actions.installed == [.zip])
        let contents = root.appending(path: FinderAction.zip.filename).appending(path: "Contents")
        func plist(_ name: String) throws -> [String: Any] {
            let data = try Data(contentsOf: contents.appending(path: name))
            return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        }
        let services = try #require(try plist("Info.plist")["NSServices"] as? [[String: Any]])
        #expect(services.count == 1)
        #expect(services.first?["NSIconName"] == nil)
        #expect(services.first?["NSSendFileTypes"] as? [String] == ["public.item"])
        let metadata = try #require(try plist("document.wflow")["workflowMetaData"] as? [String: Any])
        #expect(metadata["presentationMode"] as? Int == 15)
        #expect(metadata["applicationBundleID"] as? String == "com.apple.finder")
        #expect(metadata["inputTypeIdentifier"] as? String == "com.apple.Automator.fileSystemObject")
        actions.set(.extract, enabled: true)
        actions.set(.zip, enabled: false)
        #expect(actions.installed == [.extract])
        let restored = makeActions()
        restored.refresh()
        #expect(restored.installed == [.extract])
        let other = root.appending(path: FinderAction.zip.filename)
        try Data("mine".utf8).write(to: other)
        actions.set(.zip, enabled: true)
        #expect(actions.error != nil)
        actions.set(.zip, enabled: false)
        model.setEnabled(false, for: [archive])
        #expect(actions.installed.isEmpty)
        #expect(try Data(contentsOf: other) == Data("mine".utf8))
        #expect(changes == 4)
    }

    @Test func selectionsAreArgumentsAndNeverBecomeShellCode() throws {
        for action in FinderAction.allCases {
            let app = URL(fileURLWithPath: "/Test's Folder/$(name).app")
            let entries = try #require(action.workflow(application: app)["actions"] as? [[String: Any]])
            let command = try #require(entries.first?["action"] as? [String: Any])
            let parameters = try #require(command["ActionParameters"] as? [String: Any])
            #expect(parameters["inputMethod"] as? Int == 1)
            let script = try #require(parameters["COMMAND_STRING"] as? String)
            #expect(script.hasPrefix("exec /usr/bin/open -n -a '/Test'\\''s Folder/$(name).app' --args "))
            #expect(script.hasSuffix("--finder-action \(action.rawValue) \"$@\""))
            #expect(action.service["NSIconName"] == nil)
            let context = try #require(action.service["NSRequiredContext"] as? [String: String])
            #expect(context["NSApplicationIdentifier"] == "com.apple.finder")
        }
        let args = ["OpenToolbox", "--finder-action", "extract"]
        #expect(FinderRequest(arguments: args) == nil)
        #expect(FinderRequest(arguments: args + ["relative.zip"]) == nil)
        #expect(FinderRequest(arguments: args + ["/a/not.txt"]) == nil)
        #expect(FinderRequest(arguments: args + ["/a/x.zip", "/b/y.7z"])?.commonFolder == nil)
        let paths = ["/a/one $(test).ZIP", "/a/-two\n'file.rar"]
        let request = try #require(FinderRequest(arguments: args + paths))
        #expect(request.files.map(\.path) == paths)
        #expect(request.commonFolder?.path == "/a")
    }

    @Test func onlyRequestsThatNeedAnAnswerOpenAWindow() throws {
        let files = [URL(fileURLWithPath: "/a/x.zip"), URL(fileURLWithPath: "/a/y.zip")]
        for action in FinderAction.allCases {
            let request = try #require(FinderRequest(action: action, files: files))
            #expect(request.runsWithoutWindow(toolEnabled: true, engineInstalled: true) == (action != .options))
            #expect(!request.runsWithoutWindow(toolEnabled: false, engineInstalled: true))
            #expect(!request.runsWithoutWindow(toolEnabled: true, engineInstalled: false))
        }
        let scattered = try #require(
            FinderRequest(action: .extract, files: files + [URL(fileURLWithPath: "/b/z.zip")]))
        #expect(!scattered.runsWithoutWindow(toolEnabled: true, engineInstalled: true))
        let extract = try #require(FinderRequest(action: .extract, files: files))
        #expect(extract.remaining(after: 0) == extract)
        #expect(extract.remaining(after: 1).files == [files[1]])
    }

    @Test func windowlessRunReportsFailureWithTheUnfinishedArchives() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = root.appending(path: "engine")
        let script = """
            #!/bin/sh
            for a in "$@"; do case "$a" in -o*) out="${a#-o}";; esac; last="$a"; done
            case "$last" in *locked.zip) echo "Wrong password" >&2; exit 2;; esac
            echo ok > "$out/file.txt"
            """
        try Data(script.utf8).write(to: engine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
        let files = ["open.zip", "locked.zip"].map { root.appending(path: $0) }
        var revealed: [URL] = []
        let jobs = WindowlessArchiveJobs(statusDelay: .seconds(600)) { revealed = $0 }
        let job = ArchiveJob(
            compresses: false, files: files, enclosesSingleFile: true,
            output: OutputDirectory(existingFolder: root), executable: engine)
        let (completed, failure) = await withCheckedContinuation { continuation in
            jobs.start(job) { continuation.resume(returning: ($0, $1)) }
            #expect(!jobs.isEmpty)
        }
        #expect(completed == 1)
        #expect(failure == ArchiveToolError.wrongPassword.localizedDescription)
        #expect(revealed.map(\.lastPathComponent) == ["open"])
        #expect(jobs.isEmpty)
    }

    @Test func quittingStopsWindowlessRunsAndTheirEngine() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = root.appending(path: "engine")
        let pidFile = root.appending(path: "pid")
        try Data("#!/bin/sh\necho $$ > '\(pidFile.path)'\nexec sleep 60\n".utf8).write(to: engine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
        let jobs = WindowlessArchiveJobs(statusDelay: .seconds(600)) { _ in }
        var result: (Int, String?)?
        jobs.start(ArchiveJob(
            compresses: false, files: [root.appending(path: "a.tar")],
            output: OutputDirectory(existingFolder: root), executable: engine)) { result = ($0, $1) }
        var pid: pid_t?
        for _ in 0..<200 where pid == nil {
            try await Task.sleep(for: .milliseconds(25))
            pid = (try? String(contentsOf: pidFile, encoding: .utf8))
                .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let engineID = try #require(pid)
        await jobs.cancelAll()
        #expect(jobs.isEmpty)
        #expect(result?.0 == 0)
        #expect(result?.1 == nil)
        #expect(kill(engineID, 0) != 0)
    }

    @Test func finderExtractionContainsEvenASingleHiddenFile() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appending(path: "report.zip")
        let result = try await ArchiveTool.extract(
            archive, executable: archive, output: OutputDirectory(existingFolder: root),
            tool: "files.archive", encloseSingleFile: true
        ) { _, args, _ in
            let flag = try #require(args.first { $0.hasPrefix("-o") })
            let dest = URL(fileURLWithPath: String(flag.dropFirst(2)))
            try Data([1]).write(to: dest.appending(path: ".hidden"))
            return EngineProcessResult(exitCode: 0, stdout: Data(), stderr: Data())
        }
        #expect(result.output.lastPathComponent == "report")
        #expect(try Data(contentsOf: result.output.appending(path: ".hidden")) == Data([1]))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: ".hidden").path))
    }

    @Test func directOutputNeverReplacesFilesOrFollowsSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appending(path: "sample.zip")
        try Data([1]).write(to: original)
        let output = OutputDirectory(existingFolder: root)
        let result = try output.writeNewFile(for: "files.archive", preferredName: "sample.zip") {
            try Data([2]).write(to: $0)
        }
        #expect(result.lastPathComponent == "sample 2.zip")
        #expect(try Data(contentsOf: original) == Data([1]))
        let alias = root.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        #expect(throws: (any Error).self) {
            try OutputDirectory(existingFolder: alias).runDirectory(for: "files.archive")
        }
    }
}
