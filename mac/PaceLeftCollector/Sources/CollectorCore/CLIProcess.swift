import Foundation

/// Runs a provider's CLI once and returns its standard output. Standard error is discarded, so
/// nothing the CLI logs ends up in PaceLeft's output.
enum CLIProcess {
    enum Failure: Error { case notLaunched, timedOut }

    static func run(_ path: String, _ arguments: [String], in directory: URL,
                    timeout: TimeInterval) async throws(Failure) -> (output: Data, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do {
            return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(output: Data, status: Int32), Error>) in
                let once = OnceBox(cont)
                let result = ResultBox()
                // Done when the output has ended and the process has exited, in either order.
                // Not `waitUntilExit()`: off the main thread it can miss the exit and never return.
                process.terminationHandler = {
                    if let r = result.set(status: $0.terminationStatus) { once.resume(.success(r)) }
                }
                do { try process.run() } catch { once.resume(.failure(Failure.notLaunched)); return }
                // Read while it runs: the output can be larger than the pipe buffer.
                DispatchQueue.global().async {
                    let data = stdout.fileHandleForReading.readDataToEndOfFile()
                    if let r = result.set(output: data) { once.resume(.success(r)) }
                }
                // Always answers by the deadline, even if the process ignores the signal or left a
                // child holding the pipe: a caller that waits forever never reads again.
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    once.resume(.failure(Failure.timedOut))
                    if process.isRunning { process.terminate() }
                }
            }
        } catch let f as Failure {
            throw f
        } catch {
            throw .notLaunched
        }
    }
}

/// Resumes a continuation once, from any thread.
final class OnceBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    init(_ c: CheckedContinuation<T, Error>) { continuation = c }
    func resume(_ result: Result<T, Error>) {
        let c: CheckedContinuation<T, Error>? = lock.withLock { defer { continuation = nil }; return continuation }
        c?.resume(with: result)
    }
}

/// Collects a process's output and exit status from two threads.
private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var output: Data?
    private var status: Int32?

    /// Returns the result once both parts are in.
    func set(output: Data? = nil, status: Int32? = nil) -> (output: Data, status: Int32)? {
        lock.withLock {
            if let output { self.output = output }
            if let status { self.status = status }
            guard let o = self.output, let s = self.status else { return nil }
            return (o, s)
        }
    }
}
