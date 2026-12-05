import Darwin
import Foundation
import libzstd

/// Extracts selected regular files and directories from a conda `.conda` package: a ZIP container
/// whose stored `pkg-*.tar.zst` member holds a Zstandard-compressed tar of the install prefix.
/// Only this code creates filesystem entries; entries outside `includedPrefixes` are never written.
enum EngineConda {
    private static let maxStreamBytes: Int64 = 512 * 1_024 * 1_024
    private static let chunkSize = 64 * 1_024

    static func extract(
        _ archive: FileHandle,
        size: Int64,
        packagePath: String,
        includedPrefixes: [String],
        into directory: EngineDirectory,
        didExtractChunk: () throws -> Void
    ) throws {
        let prefixes = includedPrefixes.map { EngineTarXZ.normalizedPrefix($0) }
        guard !prefixes.isEmpty, prefixes.allSatisfy({ !$0.isEmpty }) else { throw EngineStoreError.invalidArchive }
        let member = try EngineZIP.storedMember(archive, size: size, path: packagePath)
        guard member.size > 0 else { throw EngineStoreError.invalidArchive }

        var parser = EngineTarXZ.TarParser(
            root: directory, includedPrefixes: prefixes, maxStreamBytes: Self.maxStreamBytes
        )
        guard let stream = ZSTD_createDStream() else { throw EngineStoreError.invalidArchive }
        defer { ZSTD_freeDStream(stream) }
        guard ZSTD_isError(ZSTD_initDStream(stream)) == 0 else { throw EngineStoreError.invalidArchive }
        let destination = UnsafeMutableRawPointer.allocate(byteCount: Self.chunkSize, alignment: 1)
        defer { destination.deallocate() }

        try archive.seek(toOffset: UInt64(member.offset))
        var crc = EngineZIP.CRC32()
        var remaining = member.size
        var frameComplete = false
        while remaining > 0 {
            try Task.checkCancellation()
            let chunk = try EngineZIP.read(archive, min(remaining, Self.chunkSize))
            remaining -= chunk.count
            chunk.withUnsafeBytes { crc.update($0) }
            try chunk.withUnsafeBytes { source in
                var input = ZSTD_inBuffer(src: source.baseAddress, size: source.count, pos: 0)
                var outputFull = false
                repeat {
                    let consumedBefore = input.pos
                    var output = ZSTD_outBuffer(dst: destination, size: Self.chunkSize, pos: 0)
                    let result = ZSTD_decompressStream(stream, &output, &input)
                    guard ZSTD_isError(result) == 0 else { throw EngineStoreError.invalidArchive }
                    frameComplete = result == 0
                    outputFull = output.pos == output.size
                    if output.pos > 0 {
                        try parser.feed(UnsafeBufferPointer(
                            start: destination.assumingMemoryBound(to: UInt8.self), count: output.pos
                        ))
                        try didExtractChunk()
                    }
                    guard output.pos > 0 || input.pos > consumedBefore || input.pos == input.size else {
                        throw EngineStoreError.invalidArchive
                    }
                } while input.pos < input.size || (outputFull && !frameComplete)
            }
        }
        guard frameComplete, crc.checksum == member.crc32 else { throw EngineStoreError.invalidArchive }
        try parser.finish()

        let device = try directory.metadata().st_dev
        var entries = 0
        var bytes: Int64 = 0
        try EngineTarXZ.verify(directory, device: device, depth: 0, entries: &entries, bytes: &bytes)
    }
}
