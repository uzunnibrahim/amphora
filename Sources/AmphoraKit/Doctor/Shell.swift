import Foundation

enum Shell {
    struct Result {
        let status: Int32
        let output: String
    }

    /// Runs a tool and returns its combined output, or nil if it could not be
    /// started or outlived the timeout. Doctor must never hang on a wedged
    /// Wine install, so every external call goes through here.
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 15) -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return Result(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }
}
