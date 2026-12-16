import Foundation

enum Shell {
    struct Result {
        let status: Int32
        let output: String
    }

    /// Accumulates pipe output on a background thread, piece by piece, so what
    /// has arrived can be read while the pipe is still open.
    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            lock.unlock()
        }

        var contents: Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    /// Runs a tool and returns its combined output, or nil if it could not be
    /// started or outlived the timeout. Doctor and launch must never hang on a
    /// wedged Wine install, so every external call goes through here.
    ///
    /// Output is drained while the tool runs. Reading only after it exits
    /// deadlocks as soon as the output outgrows the pipe buffer, which
    /// `ps -axww` on a busy Mac does.
    static func run(_ executable: String, _ arguments: [String],
                    environment: [String: String]? = nil, timeout: TimeInterval = 15) -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        let buffer = Buffer()
        let drained = DispatchSemaphore(value: 0)
        let handle = pipe.fileHandleForReading
        do {
            try process.run()
        } catch {
            return nil
        }
        DispatchQueue.global().async {
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
            }
            drained.signal()
        }

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = drained.wait(timeout: .now() + 2)
            return nil
        }
        // Children that inherited the pipe (wine --no-wait leaves some, and a
        // wineserver this call started is one) can keep it open; do not wait on
        // them forever. What the tool itself printed has arrived by now, and is
        // returned whether or not the pipe ever closes.
        _ = drained.wait(timeout: .now() + 5)
        return Result(status: process.terminationStatus, output: String(decoding: buffer.contents, as: UTF8.self))
    }
}
