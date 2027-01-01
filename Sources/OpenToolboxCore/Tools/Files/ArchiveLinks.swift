import Darwin
import Foundation

/// Symbolic links stored in a ZIP, such as those inside app frameworks.
///
/// 7-Zip never creates them: it extracts everything else, and the links are added to the finished
/// tree afterwards, so no archive entry can be written through a link.
struct ArchiveLinks {
    struct Link: Equatable {
        let path: String
        let size: Int
    }

    private static let maximumLinks = 4_096
    private static let maximumHops = 32
    private static let maximumDepth = 128
    private static let batchSize = 200

    private(set) var targets: [(path: String, target: String)] = []
    private(set) var fileCount = 0

    static func isZIP(_ archive: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: archive) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data([0x50, 0x4b, 0x03, 0x04])
    }

    static func listArguments(archive: URL) -> [String] {
        ["l", "-slt", "-ba", "-spd", "-tzip", "--", archive.path]
    }

    static func readArguments(_ links: some Sequence<Link>, archive: URL) -> [String] {
        ["x", "-so", "-bd", "-spd", "-ssc", "-tzip"] + links.map { "-i!\($0.path)" } + ["--", archive.path]
    }

    /// Reads the listing as bytes: `Character` splitting would join a name's trailing carriage return
    /// to the line break after it and miss the next line.
    static func parseListing(_ listing: Data) throws -> (links: [Link], fileCount: Int) {
        var links: [Link] = []
        var fileCount = 0
        var path = ""
        var size = 0
        var isFolder = false
        func value(_ line: Data, _ key: String) -> String? {
            line.starts(with: key.utf8) ? String(decoding: line.dropFirst(key.utf8.count), as: UTF8.self) : nil
        }
        for line in listing.split(separator: 0x0a) {
            if let name = value(line, "Path = ") {
                path = name
                size = 0
                isFolder = false
            } else if let folder = value(line, "Folder = ") {
                isFolder = folder == "+"
                if !isFolder { fileCount += 1 }
            } else if let text = value(line, "Size = ") {
                size = Int(text) ?? 0
            } else if let attributes = value(line, "Attributes = "), attributes.split(separator: " ").last?.first == "l" {
                guard !isFolder, links.count < maximumLinks, size > 0, size < Int(PATH_MAX) else {
                    throw ArchiveToolError.unsafeArchiveEntry(path)
                }
                links.append(Link(path: path, size: size))
            }
        }
        return (links, fileCount - links.count)
    }

    /// Finds the links in `archive` and reads their targets. Returns nil if there are none, or if
    /// the archive can't be listed.
    static func read(
        from archive: URL, password: String?, executable: URL, standardInput: Data, runner: ArchiveTool.Runner
    ) async throws -> ArchiveLinks? {
        guard isZIP(archive) else { return nil }
        let listing = try await runner(executable, listArguments(archive: archive), standardInput)
        guard listing.exitCode == 0, listing.stdout.count < EngineProcess.defaultMaxOutputBytes else { return nil }
        let (links, fileCount) = try parseListing(listing.stdout)
        guard !links.isEmpty else { return nil }

        var result = ArchiveLinks()
        result.fileCount = fileCount
        for start in stride(from: 0, to: links.count, by: batchSize) {
            let batch = links[start..<min(start + batchSize, links.count)]
            let output = try await runner(executable, readArguments(batch, archive: archive), standardInput)
            try ArchiveTool.checkExtraction(output, executable: executable, password: password)
            var contents = output.stdout[...]
            guard contents.count == batch.reduce(0, { $0 + $1.size }) else {
                throw ArchiveToolError.unsafeArchiveEntry(batch[start].path)
            }
            for link in batch {
                guard let target = String(validating: contents.prefix(link.size), as: UTF8.self) else {
                    throw ArchiveToolError.unsafeArchiveEntry(link.path)
                }
                contents = contents.dropFirst(link.size)
                result.targets.append((link.path, target))
            }
        }
        return result
    }

    /// Adds the links to a tree that holds no links yet. Throws unless every link leads to an
    /// existing item inside `root`.
    func create(in root: URL) throws {
        for (path, target) in targets {
            try Task.checkCancellation()
            let parts = Self.components(path)
            guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  target.utf8.first != 0x2f, !target.utf8.contains(0) else {
                throw ArchiveToolError.unsafeArchiveEntry(path)
            }
            var directory = root.path
            for part in parts.dropLast() {
                directory += "/" + part
                if mkdir(directory, 0o755) != 0 {
                    guard errno == EEXIST, Self.type(directory) == S_IFDIR else {
                        throw ArchiveToolError.unsafeArchiveEntry(path)
                    }
                }
            }
            guard symlink(target, root.path + "/" + path) == 0 else {
                throw ArchiveToolError.unsafeArchiveEntry(path)
            }
        }
        for (path, _) in targets {
            try Task.checkCancellation()
            try Self.validate(path, in: root)
        }
        var finished: Set<FileID> = []
        try Self.refuseCycles(in: root.path, open: [], finished: &finished)
    }

    private struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    /// Walks folders through links as the file system resolves them, so a folder that leads back to
    /// one still being walked is caught whatever its name's case or Unicode form.
    private static func refuseCycles(in directory: String, open: Set<FileID>, finished: inout Set<FileID>) throws {
        var info = stat()
        guard stat(directory, &info) == 0 else {
            throw ArchiveToolError.unsafeArchiveEntry((directory as NSString).lastPathComponent)
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { return }
        let id = FileID(device: info.st_dev, inode: info.st_ino)
        guard !open.contains(id), open.count <= maximumDepth else {
            throw ArchiveToolError.unsafeArchiveEntry((directory as NSString).lastPathComponent)
        }
        guard !finished.contains(id) else { return }
        for name in try FileManager.default.contentsOfDirectory(atPath: directory) {
            try Task.checkCancellation()
            try refuseCycles(in: directory + "/" + name, open: open.union([id]), finished: &finished)
        }
        finished.insert(id)
    }

    private static func validate(_ path: String, in root: URL) throws {
        let unsafe = ArchiveToolError.unsafeArchiveEntry(path)
        var resolved: [String] = []
        var pending = Array(components(path).reversed())
        var hops = 0
        while let part = pending.popLast() {
            if part == "." { continue }
            if part == ".." {
                guard resolved.popLast() != nil else { throw unsafe }
                continue
            }
            let location = ([root.path] + resolved + [part]).joined(separator: "/")
            switch type(location) {
            case S_IFLNK:
                hops += 1
                guard hops <= maximumHops,
                      let target = try? FileManager.default.destinationOfSymbolicLink(atPath: location),
                      target.utf8.first != 0x2f else { throw unsafe }
                pending += components(target).map { $0.isEmpty ? "." : $0 }.reversed()
            case S_IFDIR:
                resolved.append(part)
            case S_IFREG:
                guard pending.isEmpty else { throw unsafe }
                resolved.append(part)
            default:
                throw unsafe
            }
        }
    }

    /// Splits on the `/` byte as the file system does. `Character` splitting would miss a slash
    /// followed by a combining mark.
    private static func components(_ path: String) -> [String] {
        path.utf8.split(separator: 0x2f, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func type(_ path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }
}
