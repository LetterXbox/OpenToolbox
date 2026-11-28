import Darwin
import Foundation

/// Runs a system command and drains both pipes concurrently so neither can stall the child.
enum MacUtilityCommand {
    struct Output: Sendable {
        let status: Int32?
        let stdout: Data
        let stderr: Data
        let stdinWriteError: Int32?
    }

    @MainActor
    static func execute(_ executable: String, arguments: [String], standardInput: Data? = nil) async throws -> Output {
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        let inputPipe = standardInput != nil ? Pipe() : nil
        let (statuses, statusContinuation) = AsyncStream<Int32>.makeStream()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        process.terminationHandler = { child in
            statusContinuation.yield(child.terminationStatus)
            statusContinuation.finish()
        }

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            do {
                try process.run()
            } catch {
                if let inputPipe {
                    try? inputPipe.fileHandleForWriting.close()
                }
                statusContinuation.finish()
                throw error
            }
            let outputReader = output.fileHandleForReading
            let errorReader = errors.fileHandleForReading
            async let standardOutput = read(outputReader)
            async let standardError = read(errorReader)
            async let stdinError = writeStandardInput(standardInput, to: inputPipe?.fileHandleForWriting)

            var iterator = statuses.makeAsyncIterator()
            let status = await iterator.next()
            let (data, diagnostics, writeErr) = try await (standardOutput, standardError, stdinError)
            try Task.checkCancellation()
            return Output(status: status, stdout: data, stderr: diagnostics, stdinWriteError: writeErr)
        } onCancel: {
            Task { @MainActor in
                if process.isRunning { process.terminate() }
            }
        }
    }

    @MainActor
    static func run(_ executable: String, arguments: [String], standardInput: Data? = nil) async throws -> Data {
        let result = try await execute(executable, arguments: arguments, standardInput: standardInput)
        let commandName = URL(fileURLWithPath: executable).lastPathComponent
        guard result.status == 0 else {
            let detail = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandError(command: commandName, status: result.status, detail: detail)
        }
        if let writeErr = result.stdinWriteError {
            throw CommandError(
                command: commandName,
                status: result.status,
                detail: coreLocalized("Could not deliver standard input to \(commandName) (error \(writeErr)).")
            )
        }
        return result.stdout
    }

    private static func writeStandardInput(_ data: Data?, to handle: FileHandle?) async -> Int32? {
        guard let data, let handle else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let fd = handle.fileDescriptor
                defer { try? handle.close() }
                guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else {
                    continuation.resume(returning: errno)
                    return
                }
                var writeError: Int32?
                data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    var written = 0
                    while written < raw.count {
                        let count = write(fd, base.advanced(by: written), raw.count - written)
                        if count > 0 {
                            written += count
                        } else if count < 0 && errno == EINTR {
                            continue
                        } else {
                            writeError = errno
                            break
                        }
                    }
                }
                continuation.resume(returning: writeError)
            }
        }
    }

    private static func read(_ handle: FileHandle) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try handle.readToEnd() ?? Data() })
            }
        }
    }

    private struct CommandError: LocalizedError {
        let command: String
        let status: Int32?
        let detail: String

        var errorDescription: String? {
            if !detail.isEmpty { return detail }
            if let status { return coreLocalized("\(command) failed with exit status \(status).") }
            return coreLocalized("\(command) ended before reporting an exit status.")
        }
    }
}
