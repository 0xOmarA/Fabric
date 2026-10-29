internal import Foundation
internal import Synchronization

/// Runs short system tools (`hdiutil`, `lsof`, `shasum`) and one-shot scripts to completion.
///
/// The caller awaits the result without holding a thread: the output is read by the pipes' readability handlers
/// and the exit arrives through the termination handler, so a tool that runs for seconds (a spec check, a disk
/// image) does not take one of the few threads of Swift's cooperative pool away from the other tests. There is no
/// deadline; long-lived processes go through `ManagedProcess` instead.
enum CommandRunner {
    /// What a finished command produced.
    struct Output: Sendable, Equatable {
        /// The exit status.
        let status: Int32
        /// Standard output.
        let standardOutput: String
        /// Standard error.
        let standardError: String

        /// Standard output and standard error, for failure messages.
        var text: String {
            standardOutput + standardError
        }
    }

    /// Runs `executable` with `arguments`, feeds it `input` on standard input, and returns its status and
    /// output once it exited and both of its output streams ended. The input is written from a queue of its own
    /// while the output is read, so a tool may write as much as it likes before it reads all of its input.
    static func run(
        _ executable: String, _ arguments: [String], input: Data? = nil, environment: [String: String] = [:]
    ) async throws(HarnessFailure) -> Output {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let output = Pipe()
        let errors = Pipe()
        let inputPipe = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input == nil ? FileHandle.nullDevice : inputPipe
        let collection = CommandCollection()
        let result: Result<Output, HarnessFailure> = await withCheckedContinuation { continuation in
            collection.onCompletion { continuation.resume(returning: .success($0)) }
            Self.collect(output.fileHandleForReading, into: collection, stream: .standardOutput)
            Self.collect(errors.fileHandleForReading, into: collection, stream: .standardError)
            process.terminationHandler = { finished in
                collection.finish(status: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                output.fileHandleForReading.readabilityHandler = nil
                errors.fileHandleForReading.readabilityHandler = nil
                /* Process.run throws Cocoa errors; their text is the reason. */
                continuation.resume(returning: .failure(.launchFailed(name: executable, reason: "\(error)")))
                return
            }
            if let input {
                let writer = inputPipe.fileHandleForWriting
                DispatchQueue.global().async {
                    try? writer.write(contentsOf: input)
                    try? writer.close()
                }
            }
        }
        return try result.get()
    }

    /// Appends everything `reader` delivers to `stream` of `collection` until end of file. The handler holds
    /// `reader` until then, so the read end outlives Foundation's release of the pipe after the exit.
    private static func collect(_ reader: FileHandle, into collection: CommandCollection, stream: CommandStream) {
        reader.readabilityHandler = { _ in
            let data = reader.availableData
            guard data.isEmpty else {
                collection.append(data, to: stream)
                return
            }
            reader.readabilityHandler = nil
            collection.end(stream)
        }
    }
}

/// One of the two output streams of a command.
private enum CommandStream: Sendable, Hashable {
    /// Standard output.
    case standardOutput
    /// Standard error.
    case standardError
}

/// The output of one command as it arrives, and the caller to resume once the exit and both ends came.
private final class CommandCollection: Sendable {
    /// The guarded state.
    private let state = Mutex(Collected())

    /// What was collected so far.
    private struct Collected {
        /// Standard output bytes.
        var standardOutput = Data()
        /// Standard error bytes.
        var standardError = Data()
        /// The streams that reached end of file.
        var ended: Set<CommandStream> = []
        /// The exit status once the command exited.
        var status: Int32?
        /// Called once with the output when everything arrived.
        var completion: (@Sendable (CommandRunner.Output) -> Void)?
    }

    /// Registers what to call with the output once the exit and both ends arrived.
    func onCompletion(_ completion: @escaping @Sendable (CommandRunner.Output) -> Void) {
        state.withLock { $0.completion = completion }
    }

    /// Adds bytes to `stream`.
    func append(_ data: Data, to stream: CommandStream) {
        state.withLock { collected in
            switch stream {
            case .standardOutput: collected.standardOutput.append(data)
            case .standardError: collected.standardError.append(data)
            }
        }
    }

    /// Records the end of `stream`.
    func end(_ stream: CommandStream) {
        complete { $0.ended.insert(stream) }
    }

    /// Records the exit status.
    func finish(status: Int32) {
        complete { $0.status = status }
    }

    /// Applies `change`, then calls the completion once, when the exit and both ends are in.
    private func complete(_ change: (inout Collected) -> Void) {
        let finished = state.withLock { collected -> Completion? in
            change(&collected)
            guard let status = collected.status, collected.ended.count == 2, let completion = collected.completion else {
                return nil
            }
            collected.completion = nil
            return Completion(
                call: completion,
                output: CommandRunner.Output(
                    status: status, standardOutput: String(decoding: collected.standardOutput, as: UTF8.self),
                    standardError: String(decoding: collected.standardError, as: UTF8.self)))
        }
        guard let finished else {
            return
        }
        finished.call(finished.output)
    }

    /// A completion taken out of the state to be called outside the lock.
    private struct Completion {
        /// What to call.
        let call: @Sendable (CommandRunner.Output) -> Void
        /// What to call it with.
        let output: CommandRunner.Output
    }
}
