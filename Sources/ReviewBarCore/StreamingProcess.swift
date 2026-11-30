import Foundation

public enum AskError: Error, Equatable {
    case claudeNotFound, failed(String), sessionMissing
}

/// A child process whose stdout is delivered line by line.
public protocol LineProcess: Sendable {
    func start(arguments: [String], stdin: Data, environment: [String: String]) -> AsyncThrowingStream<String, Error>
    func stop()
}

/// Runs one child at a time. stdout is split into lines; stderr is kept for errors. The stream
/// finishes throwing `AskError.failed(stderr prefix)` when the child exits non-zero without having
/// printed a stream-json `result` line (`AskError.sessionMissing` if stderr says the session is gone).
/// A run ended by `stop()` finishes without error.
public final class StreamingProcess: LineProcess, @unchecked Sendable {
    let executable: URL
    let workingDirectory: URL

    private let lock = NSLock()
    private var current: Process?
    private var stopRequested = false

    public init(executable: URL, workingDirectory: URL) {
        self.executable = executable
        self.workingDirectory = workingDirectory
    }

    /// The local `claude` CLI, run in the empty `claude-cwd` directory.
    public static func claude() throws -> StreamingProcess {
        guard let exe = ProcessClaudeRunner.findExecutable(),
            let cwd = try? ProcessClaudeRunner.defaultWorkingDirectory()
        else { throw AskError.claudeNotFound }
        return StreamingProcess(executable: exe, workingDirectory: cwd)
    }

    public func start(
        arguments: [String], stdin: Data, environment: [String: String]
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { cont in
            let p = Process()
            p.executableURL = executable
            p.arguments = arguments
            p.currentDirectoryURL = workingDirectory
            p.environment = environment
            let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = outPipe
            p.standardError = errPipe

            let out = LineSplitter { line in
                cont.yield(line)
            }
            let err = ErrBuffer()
            let group = DispatchGroup()
            for (pipe, onData, onEOF) in [
                (outPipe, out.append, out.flush), (errPipe, err.append, {}),
            ] as [(Pipe, (Data) -> Void, () -> Void)] {
                group.enter()
                let eofLock = NSLock()
                var left = false
                pipe.fileHandleForReading.readabilityHandler = { h in
                    let d = h.availableData
                    if d.isEmpty {
                        h.readabilityHandler = nil
                        let first = eofLock.withLock { () -> Bool in
                            defer { left = true }
                            return !left
                        }
                        if first {
                            onEOF()
                            group.leave()
                        }
                    } else {
                        onData(d)
                    }
                }
            }
            let exited = DispatchSemaphore(value: 0)
            p.terminationHandler = { _ in exited.signal() }

            let busy = lock.withLock { () -> Bool in
                if current != nil { return true }
                stopRequested = false
                current = p
                return false
            }
            if busy {
                cont.finish(throwing: AskError.failed("already running"))
                return
            }
            do {
                try p.run()
            } catch {
                lock.withLock { current = nil }
                for pipe in [outPipe, errPipe] { pipe.fileHandleForReading.readabilityHandler = nil }
                cont.finish(throwing: AskError.failed(error.localizedDescription))
                return
            }

            DispatchQueue.global().async {
                // Never let a write to an already-exited child raise SIGPIPE in the host app.
                _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                if !stdin.isEmpty { try? inPipe.fileHandleForWriting.write(contentsOf: stdin) }
                try? inPipe.fileHandleForWriting.close()
            }

            DispatchQueue.global().async { [self] in
                exited.wait()
                // A grandchild may hold the pipes open; don't wait for its EOF forever.
                _ = group.wait(timeout: .now() + 2)
                let stopped = lock.withLock { () -> Bool in
                    if current === p { current = nil }
                    return stopRequested
                }
                if p.terminationStatus != 0, !stopped, !out.sawResult {
                    let msg = err.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if msg.range(of: "No conversation found", options: .caseInsensitive) != nil {
                        cont.finish(throwing: AskError.sessionMissing)
                    } else {
                        cont.finish(
                            throwing: AskError.failed(
                                msg.isEmpty ? "claude exited with status \(p.terminationStatus)" : String(msg.prefix(300))))
                    }
                } else {
                    cont.finish()
                }
            }

            cont.onTermination = { [weak self] reason in
                if case .cancelled = reason { self?.stop() }
            }
        }
    }

    /// Terminates the running child, then SIGKILLs it if it is still alive after 2 s.
    public func stop() {
        let p = lock.withLock { () -> Process? in
            guard let current, current.isRunning else { return nil }
            stopRequested = true
            return current
        }
        guard let p else { return }
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }
}

/// Splits incoming bytes on newlines; notes whether a stream-json `result` line went by.
private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var result = false
    private let emit: (String) -> Void

    init(emit: @escaping (String) -> Void) { self.emit = emit }

    var sawResult: Bool { lock.withLock { result } }

    func append(_ data: Data) {
        let lines = lock.withLock { () -> [String] in
            buffer.append(data)
            var lines: [String] = []
            while let nl = buffer.firstIndex(of: 0x0A) {
                lines.append(String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self))
                buffer.removeSubrange(buffer.startIndex...nl)
            }
            return lines
        }
        lines.forEach(deliver)
    }

    func flush() {
        let rest = lock.withLock { () -> String? in
            defer { buffer.removeAll() }
            return buffer.isEmpty ? nil : String(decoding: buffer, as: UTF8.self)
        }
        if let rest { deliver(rest) }
    }

    private func deliver(_ line: String) {
        if case .result = parseStreamLine(line) { lock.withLock { result = true } }
        emit(line)
    }
}

private final class ErrBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ d: Data) { lock.withLock { data.append(d) } }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}
