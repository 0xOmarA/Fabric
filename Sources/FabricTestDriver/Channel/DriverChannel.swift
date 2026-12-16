internal import FabricCore
internal import FabricTestChannel
internal import Foundation
internal import os

/// The JSON-lines channel between the suite and the driver: two files in one folder the suite chooses.
///
/// The suite appends one `DriverRequest` per line to `requests.jsonl`; the driver polls the file every 100 ms, takes
/// each complete new line, performs it and appends one `DriverResponse` line to `responses.jsonl`. At start the driver
/// writes a response with id `hello` carrying its status, so a reader learns the pid and the Accessibility trust
/// without asking. Files rather than a socket keep the channel readable from a shell (the preflight of `scripts/test.sh
/// platform` uses `jq`), leave a transcript of every exchange in the run folder, and need no pointer-based socket API.
/// The poll timer does nothing while a command runs, because commands spin the run loop while they wait (`Deadline`).
final class DriverChannel {
    /// The channel folder.
    let folder: URL
    /// Performs the commands.
    private let executor: CommandExecutor
    /// Whether a command is running, which makes a nested poll return at once.
    private var state = ChannelState.idle
    /// Bytes of `requests.jsonl` already taken.
    private var consumed: UInt64 = 0
    /// The poll timer, kept alive with the channel.
    private var timer: Timer?

    /// A channel over `folder`; nothing is read until `start()`.
    init(folder: URL, executor: CommandExecutor) {
        self.folder = folder
        self.executor = executor
    }

    /// The request file.
    var requests: URL { folder.appending(path: "requests.jsonl") }
    /// The response file.
    var responses: URL { folder.appending(path: "responses.jsonl") }

    /// Creates the files, skips requests written before this driver started, writes `hello` and starts polling.
    func start() throws(ChannelError) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in [requests, responses] where !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try Data().write(to: file)
            }
            consumed = try FileManager.default.attributesOfItem(atPath: requests.path(percentEncoded: false))[.size] as? UInt64 ?? 0
        } catch {
            throw .unusable(String(describing: error))
        }
        write(DriverResponse(id: "hello", result: .status(report: executor.status)))
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.poll()
            }
        }
    }

    /// Takes the complete new request lines and performs them one by one.
    private func poll() {
        guard case .idle = state else {
            return
        }
        state = .executing
        defer { state = .idle }
        newLines().forEach(handle)
    }

    /// The complete lines appended since the last poll; a partial last line is left for the next poll.
    private func newLines() -> [Data] {
        guard let handle = try? FileHandle(forReadingFrom: requests) else {
            return []
        }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: consumed)) != nil, let data = try? handle.readToEnd(),
            let lastNewline = data.lastIndex(of: UInt8(ascii: "\n"))
        else {
            return []
        }
        let complete = data[data.startIndex...lastNewline]
        consumed += UInt64(complete.count)
        return complete.split(separator: UInt8(ascii: "\n")).map { Data($0) }
    }

    /// Decodes and performs one line; an undecodable line is answered with `failed` under the id it names, if any.
    private func handle(_ line: Data) {
        guard let request = try? JSONDecoder().decode(DriverRequest.self, from: line) else {
            let id = (try? JSONDecoder().decode(RequestIdentity.self, from: line))?.id ?? "undecodable"
            write(DriverResponse(id: id, result: .failed(reason: "the request does not decode")))
            return
        }
        Log.platform.notice("test driver performs request \(request.id, privacy: .public)")
        let result = executor.perform(request)
        write(DriverResponse(id: request.id, result: result))
        if case .quitting = result {
            DriverShutdown.terminate()
        }
    }

    /// Appends one response line.
    private func write(_ response: DriverResponse) {
        do {
            let line = try JSONEncoder().encode(response) + Data("\n".utf8)
            let handle = try FileHandle(forWritingTo: responses)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } catch {
            Log.platform.error("test driver cannot write a response: \(cases: error)")
        }
    }
}

/// Whether the channel is performing a command.
enum ChannelState {
    /// Waiting for requests.
    case idle
    /// Performing one; nested polls return at once.
    case executing
}

/// The id of a request line that does not decode as a whole.
struct RequestIdentity: Decodable {
    /// The id.
    let id: String
}

/// Why the channel cannot start.
enum ChannelError: Error, Equatable {
    /// The folder or its files cannot be created or read; the reason is kept.
    case unusable(String)
}
