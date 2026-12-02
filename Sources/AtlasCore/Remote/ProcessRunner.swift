import Darwin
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

    /// Writes `input`, reads lines until `answer` returns a value, then stops the process. For tools
    /// that answer requests and keep running, whose input has to stay open meanwhile.
    static func exchange<Answer: Sendable>(
        _ executable: URL, arguments: [String], environment: [String: String], input: Data, directory: URL,
        timeout: Duration, outputLimit: Int = 16 * 1024 * 1024, answer: @escaping @Sendable (Data) throws -> Answer?
    ) async throws -> Answer {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        let stdout = Pipe(), stdin = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = stdin
        // A tool that has already quit would otherwise end Atlas with SIGPIPE.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let chunks = AsyncThrowingStream<Data, Error> { continuation in
            stdout.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { continuation.finish() } else { continuation.yield(data) }
            }
        }
        do { try process.run() } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            throw AtlasError("Atlas couldn’t start \(executable.lastPathComponent). \(error.localizedDescription)")
        }
        defer {
            stdout.fileHandleForReading.readabilityHandler = nil
            try? stdin.fileHandleForWriting.close()
            stop(process)
        }
        try? stdin.fileHandleForWriting.write(contentsOf: input)

        return try await withThrowingTaskGroup(of: Answer.self) { group in
            group.addTask {
                var pending = Data()
                var total = 0
                for try await chunk in chunks {
                    total += chunk.count
                    guard total <= outputLimit else {
                        throw AtlasError("\(executable.lastPathComponent) produced more output than Atlas accepts.")
                    }
                    pending.append(chunk)
                    while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                        let line = Data(pending[pending.startIndex..<newline])
                        pending = Data(pending[pending.index(after: newline)...])
                        if let found = try answer(line) { return found }
                    }
                }
                try Task.checkCancellation()
                throw AtlasError("\(executable.lastPathComponent) quit without answering.")
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw AtlasError("\(executable.lastPathComponent) took too long and was stopped.")
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    /// Asks a process to quit, and ends it if it hasn't a moment later.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
}
