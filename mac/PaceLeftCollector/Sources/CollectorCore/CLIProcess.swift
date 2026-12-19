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
            let output = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                let once = OnceBox(cont)
                let timedOut = Flag()
                do { try process.run() } catch { once.resume(.failure(Failure.notLaunched)); return }
                // Read while it runs: the output can be larger than the pipe buffer.
                DispatchQueue.global().async {
                    let data = stdout.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    once.resume(timedOut.value ? .failure(Failure.timedOut) : .success(data))
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if process.isRunning {
                        timedOut.value = true
                        process.terminate()
                    }
                }
            }
            return (output, process.terminationStatus)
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

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}
