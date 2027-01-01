import Foundation
import Testing

@testable import OpenToolboxCore

struct ArchiveLinksTests {
    private typealias Entry = (path: String, target: String)

    /// Extracts a fake ZIP whose regular files are `files` and whose links are `links`.
    private func extract(
        files: [String], links: [Entry], targetOutput: String? = nil, stopsAfterEngine: Bool = false,
        in directory: URL
    ) async throws -> ArchiveExtractResult {
        let archive = directory.appending(path: "app.zip")
        try Data([0x50, 0x4b, 0x03, 0x04]).write(to: archive)
        let listing = files.map { "Path = \($0)\nFolder = -\nSize = 1\nAttributes =  -rwxr-xr-x\n" }
            + links.map { "Path = \($0.path)\nFolder = -\nSize = \($0.target.utf8.count)\nAttributes =  lrwxr-xr-x\n" }
        let contents = targetOutput ?? links.map(\.target).joined()
        return try await ArchiveTool.extract(
            archive, executable: URL(fileURLWithPath: "/usr/bin/true"),
            output: OutputDirectory(baseDirectory: directory.appending(path: "out")), tool: "files.archive"
        ) { _, args, _ in
            var output = ""
            if args[0] == "l" {
                output = listing.joined(separator: "\n")
            } else if args.contains("-so") {
                #expect(args.filter { $0.hasPrefix("-i!") } == links.map { "-i!\($0.path)" })
                output = contents
            } else {
                #expect(args.contains("-snl-") == !links.isEmpty)
                let root = URL(fileURLWithPath: String(try #require(args.first { $0.hasPrefix("-o") }).dropFirst(2)))
                for file in files {
                    let url = root.appending(path: file)
                    try FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data("x".utf8).write(to: url)
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
                }
                for link in links {
                    let url = root.appending(path: link.path)
                    var isDirectory: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                        try FileManager.default.removeItem(at: url)
                    }
                }
                if stopsAfterEngine { withUnsafeCurrentTask { $0?.cancel() } }
            }
            return EngineProcessResult(exitCode: 0, stdout: Data(output.utf8), stderr: Data())
        }
    }

    @Test func keepsFrameworkLinksAndExecutableBits() async throws {
        try await withTemporaryDirectory { directory in
            let framework = "My.app/Contents/Frameworks/Kit.framework"
            let links: [Entry] = [
                ("\(framework)/Kit", "Versions/Current/Kit"),
                ("\(framework)/Resources", "Versions/Current/Resources"),
                ("\(framework)/Versions/Current", "B"),
                ("My.app/Links/Only", "../Contents/./Frameworks"),
                ("My.app/Links/Slash", "..//Contents/Frameworks/"),
            ]
            let result = try await extract(
                files: ["\(framework)/Versions/B/Kit", "\(framework)/Versions/B/Resources/Info.plist"],
                links: links, in: directory)
            #expect(result.extractedFileCount == 7)
            for (path, target) in links {
                let location = result.output.appending(path: path).path
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: location) == target)
            }
            let kit = result.output.appending(path: "\(framework)/Kit").path
            #expect(FileManager.default.isExecutableFile(atPath: kit))
            #expect(FileManager.default.fileExists(
                atPath: result.output.appending(path: "\(framework)/Resources/Info.plist").path))
        }
    }

    @Test(arguments: [["file"], ["file", "dir/inner"]], [false, true])
    func stoppingAfterTheEngineFinishesPublishesNothing(files: [String], hasLink: Bool) async throws {
        try await withTemporaryDirectory { directory in
            let links: [Entry] = hasLink ? [("l", "file")] : []
            let task = Task {
                _ = try await extract(files: files, links: links, stopsAfterEngine: true, in: directory)
            }
            await #expect(throws: CancellationError.self) { try await task.value }
            let published = FileManager.default.enumerator(atPath: directory.appending(path: "out").path)?
                .compactMap { $0 as? String } ?? []
            #expect(!published.contains { $0.hasSuffix("file") || $0.hasSuffix("app") })
        }
    }

    @Test func extractsZIPsWithoutLinksAsBefore() async throws {
        try await withTemporaryDirectory { directory in
            let result = try await extract(files: ["a", "b"], links: [], in: directory)
            #expect(result.extractedFileCount == 2)
        }
    }

    private static let unsafeLinks: [[(String, String)]] = [
        [("dir/l", "../../outside")],
        [("l", "../app/file")],
        [("l", "/etc/hosts")],
        [("l", "missing")],
        [("l", "l")],
        [("l", "m"), ("m", "l")],
        [("dir/l", ".")],
        [("dir/l", "..")],
        [("l", "file/x")],
        [("l", "file/")],
        [("dir/l", "../DIR")],
        [("dir/l", "../dir\u{200B}")],
        [("dir/l", "../other"), ("other/l", "../dir")],
        [("l", "dir/../../escape")],
        [("up", "dir"), ("l", "up/../../escape")],
        [("file", "dir")],
        [("dir", "file")],
        [("s", "dir"), ("s/l", "file")],
        [("s/l", "../file"), ("s", "dir")],
        [("l", "file"), ("l", "file")],
        [("../l", "file")],
        [("/l", "file")],
        [("dir/./l", "file")],
        [("../\u{301}l", "file")],
        [("dir/l", "../../\u{301}outside")],
        [("l", "/\u{301}etc")],
        [("l", "file\0x")],
    ]

    @Test(arguments: unsafeLinks)
    func refusesUnsafeLinks(links: [(String, String)]) async throws {
        try await withTemporaryDirectory { directory in
            await #expect(throws: ArchiveToolError.self) {
                try await extract(
                    files: ["file", "dir/inner", "other/inner"], links: links.map { (path: $0.0, target: $0.1) }, in: directory)
            }
            let out = directory.appending(path: "out")
            let published = FileManager.default.enumerator(at: out, includingPropertiesForKeys: nil)?
                .compactMap { ($0 as? URL)?.lastPathComponent } ?? []
            #expect(!published.contains("app"))
        }
    }

    @Test func refusesALinkThatReplacesAFileBesideACarriageReturnName() async throws {
        _ = try await withTemporaryDirectory { directory in
            await #expect(throws: ArchiveToolError.self) {
                try await extract(
                    files: ["a", "hidden\r", "victim"], links: [("victim", "a")], in: directory)
            }
        }
    }

    @Test func refusesTargetsThatDoNotMatchTheListing() async throws {
        try await withTemporaryDirectory { directory in
            for output in ["fil", "filefile"] {
                await #expect(throws: ArchiveToolError.unsafeArchiveEntry("l")) {
                    try await extract(
                        files: ["file"], links: [("l", "file")], targetOutput: output, in: directory)
                }
            }
        }
    }

    @Test func refusesOversizedAndEmptyTargets() {
        for size in [0, Int(PATH_MAX)] {
            #expect(throws: ArchiveToolError.unsafeArchiveEntry("l")) {
                try ArchiveLinks.parseListing(Data("Path = l\nSize = \(size)\nAttributes =  lrwxr-xr-x\n".utf8))
            }
        }
    }

    @Test func countsFilesWhoseNamesEndInACarriageReturn() async throws {
        try await withTemporaryDirectory { directory in
            let result = try await extract(
                files: ["dir/Icon\r", "dir/file"], links: [("l", "dir/file")], in: directory)
            #expect(result.extractedFileCount == 3)
            let listing = "Path = Icon\r\nFolder = -\nSize = 1\nAttributes =  -rw-r--r--\n"
            #expect(try ArchiveLinks.parseListing(Data(listing.utf8)).fileCount == 1)
        }
    }

    @Test func refusesFoldersMarkedAsLinks() {
        let listing = "Path = d\nFolder = +\nSize = 1\nAttributes = D lrwxr-xr-x\n"
        #expect(throws: ArchiveToolError.unsafeArchiveEntry("d")) {
            try ArchiveLinks.parseListing(Data(listing.utf8))
        }
    }

    @Test func otherFormatsKeepTheEnginesOwnLinkHandling() {
        let args = ArchiveTool.extractArguments(
            archive: URL(fileURLWithPath: "/a.tar"), destinationDirectory: URL(fileURLWithPath: "/o"))
        #expect(args == ["x", "-y", "-bd", "-spd", "-o/o", "--", "/a.tar"])
    }
}
