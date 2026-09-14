import Foundation

enum Shell {
    struct Result {
        let status: Int32
        let output: String
    }

    /// Accumulates pipe output on a background thread.
    private final class Buffer: @unchecked Sendable {
        var data = Data()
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
            buffer.data = handle.readDataToEndOfFile()
            drained.signal()
        }

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = drained.wait(timeout: .now() + 2)
            return nil
        }
        // Children that inherited the pipe (wine --no-wait leaves some) can keep
        // it open; do not wait on them forever.
        _ = drained.wait(timeout: .now() + 5)
        return Result(status: process.terminationStatus, output: String(decoding: buffer.data, as: UTF8.self))
    }
}
