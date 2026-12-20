import Foundation

public struct ProcessOutput: Sendable, Equatable {
    public var status: Int32
    public var stdout: String
    public var stderr: String

    public init(status: Int32, stdout: String, stderr: String) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Launches a program with an argument vector (never through a shell).
public protocol CommandRunner: Sendable {
    func run(executable: String, arguments: [String], timeout: Double) async throws -> ProcessOutput
}

private final class ProcessBox: @unchecked Sendable {
    let process = Process()
}

public struct SystemCommandRunner: CommandRunner {
    /// Output beyond this size is discarded to bound memory.
    public static let maxOutputBytes = 512 * 1_024

    public init() {}

    public func run(executable: String, arguments: [String], timeout: Double) async throws -> ProcessOutput {
        let box = ProcessBox()
        return try await withTimeout(seconds: timeout) {
            try await withTaskCancellationHandler {
                try await Self.launch(box, executable: executable, arguments: arguments)
            } onCancel: {
                if box.process.isRunning { box.process.terminate() }
            }
        }
    }

    private static func drain(_ handle:FileHandle, limit:Int) -> Data {
        var output = Data()
        while let part = try? handle.read(upToCount:65536), !part.isEmpty {
            output.append(part.prefix(limit-output.count))
        }
        return output
    }

    private static func launch(_ box: ProcessBox, executable: String, arguments: [String]) async throws -> ProcessOutput {
        let process = box.process
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessOutput, Error>) in
            let group = DispatchGroup()
            let stdout = LockedValue(Data())
            let stderr = LockedValue(Data())
            group.enter(); group.enter(); group.enter()
            DispatchQueue.global(qos: .utility).async {
                let d = drain(out.fileHandleForReading,limit:maxOutputBytes)
                stdout.set(d.prefix(maxOutputBytes))
                group.leave()
            }
            DispatchQueue.global(qos: .utility).async {
                let d = drain(err.fileHandleForReading,limit:16384)
                stderr.set(d.prefix(16 * 1_024))
                group.leave()
            }
            process.terminationHandler = { _ in group.leave() }
            do {
                try Task.checkCancellation()
                try process.run()
                if Task.isCancelled && process.isRunning { process.terminate() }
            } catch {
                try? out.fileHandleForWriting.close()
                try? err.fileHandleForWriting.close()
                continuation.resume(throwing: error)
                return
            }
            group.notify(queue: .global(qos: .utility)) {
                continuation.resume(returning: ProcessOutput(
                    status: process.terminationStatus,
                    stdout: String(decoding: stdout.value, as: UTF8.self),
                    stderr: String(decoding: stderr.value, as: UTF8.self)))
            }
        }
    }
}
