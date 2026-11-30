import Foundation

public struct ProcessError: Error, LocalizedError {
    public var message: String
    public var errorDescription: String? { message }
}

/// Runs a bundled tool with an argument array (never through a shell), streaming its
/// stdout+stderr as lines. Every line is delivered before `run` returns. Cancelling the
/// Swift task terminates the child process.
public final class ProcessRunner: @unchecked Sendable {
    public init() {}

    public func run(_ executable: URL, _ arguments: [String],
                    onLine: @escaping @Sendable (String) -> Void) async throws -> Int32 {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int32, Error>) in
                // Resume only when BOTH the output hit EOF and the process exited, so no output
                // is lost and nothing arrives after we return. (Not waitUntilExit(): it spins a
                // run loop and can hang forever on a background thread.)
                let done = DispatchGroup()
                done.enter(); done.enter()
                process.terminationHandler = { _ in done.leave() }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    cont.resume(throwing: ProcessError(
                        message: "Couldn't start \(executable.lastPathComponent): \(error.localizedDescription)"))
                    return
                }
                if Task.isCancelled { process.terminate() }

                let reader = pipe.fileHandleForReading
                DispatchQueue.global(qos: .userInitiated).async {
                    var splitter = LineSplitter()
                    while true {
                        let data = reader.availableData
                        if data.isEmpty { break }
                        splitter.feed(data, emit: onLine)
                    }
                    splitter.finish(emit: onLine)
                    done.leave()
                }
                done.notify(queue: .global()) { cont.resume(returning: process.terminationStatus) }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

/// Splits a byte stream on \n and \r (ffmpeg/comskip redraw progress with \r).
struct LineSplitter {
    private var buffer = Data()

    mutating func feed(_ data: Data, emit: (String) -> Void) {
        buffer.append(data)
        while let i = buffer.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            let line = String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...i)
            if !line.isEmpty { emit(line) }
        }
    }

    mutating func finish(emit: (String) -> Void) {
        if !buffer.isEmpty { emit(String(decoding: buffer, as: UTF8.self)); buffer.removeAll() }
    }
}
