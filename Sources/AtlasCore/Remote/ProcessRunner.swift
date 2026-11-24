import Foundation

/// Runs a trusted system tool (never anything from a package) with a deadline and an output cap.
enum ProcessRunner {
    struct Result: Sendable {
        let status: Int32
        let output: Data
        let errorOutput: String
    }

    /// Collects pipe output from readability handlers, which run on arbitrary threads.
    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private(set) var overflowed = false
        let limit: Int
        init(limit: Int) { self.limit = limit }

        func append(_ chunk: Data) {
            lock.withLock {
                if data.count + chunk.count > limit { overflowed = true } else { data.append(chunk) }
            }
        }
        var value: Data { lock.withLock { data } }
        var didOverflow: Bool { lock.withLock { overflowed } }
    }

    static func run(
        _ executable: URL, arguments: [String], environment: [String: String], input: Data? = nil,
        directory: URL? = nil, timeout: Duration = .seconds(60), outputLimit: Int = 64 * 1024 * 1024
    ) async throws -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        if let directory { process.currentDirectoryURL = directory }
        let stdout = Pipe(), stderr = Pipe(), stdin = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin

        let output = Buffer(limit: outputLimit)
        let errors = Buffer(limit: 65_536)
        stdout.fileHandleForReading.readabilityHandler = { output.append($0.availableData) }
        stderr.fileHandleForReading.readabilityHandler = { errors.append($0.availableData) }

        let watchdog = Task.detached {
            try await Task.sleep(for: timeout)
            if process.isRunning { process.terminate() }
        }
        defer { watchdog.cancel() }

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: AtlasError("Atlas couldn’t start \(executable.lastPathComponent). \(error.localizedDescription)"))
                    return
                }
                if let input {
                    let writer = stdin.fileHandleForWriting
                    DispatchQueue.global().async {
                        try? writer.write(contentsOf: input)
                        try? writer.close()
                    }
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil
        output.append((try? stdout.fileHandleForReading.readToEnd()) ?? Data())
        errors.append((try? stderr.fileHandleForReading.readToEnd()) ?? Data())
        try Task.checkCancellation()
        if process.terminationReason == .uncaughtSignal {
            throw AtlasError("\(executable.lastPathComponent) took too long and was stopped.")
        }
        if output.didOverflow {
            throw AtlasError("\(executable.lastPathComponent) produced more output than Atlas accepts.")
        }
        return Result(status: status, output: output.value, errorOutput: String(decoding: errors.value, as: UTF8.self))
    }
}
