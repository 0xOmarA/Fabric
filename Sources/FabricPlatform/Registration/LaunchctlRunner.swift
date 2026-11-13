internal import FabricCore
package import Foundation
internal import Network
internal import Synchronization
internal import os

/// One `launchctl` command a suite agent job's registration runs (`LaunchdJobRegistration`), always for its own label
/// and, for `bootstrap`, its own job file.
package enum LaunchctlCommand: String, Sendable, Equatable, CaseIterable {
    /// Loads the job file into the user's GUI domain.
    case bootstrap
    /// Removes the job's label from the domain.
    case bootout
    /// Asks whether the domain lists the label.
    case print
}

/// Who executes a suite agent job's `launchctl` commands.
///
/// macOS ties a launchd job to the coalition of the process that loaded it. When a test copy loaded its own agent job
/// and then quit while the agent ran on for about 30 s, macOS recorded the copy as an app running in the background and
/// presented its "App Running in Background" alert on the screen of the person at the Mac, once for each new copy path.
/// The acceptance runner therefore offers to run the commands itself: a launch that names its socket in
/// `FABRIC_SUITE_LAUNCHD` asks it (`LaunchctlRunner`), so the job belongs to the runner and a quit of the copy is just
/// a quit. The registration still decides when to load and remove the job; only who executes the command changes.
///
/// Only a suite bundle on a data root of its own reaches this (`AgentJobChoice.suite`, read only after the suite mark);
/// the shipping app registers its agent through Service Management and never reads the variable.
///
/// ```swift
/// let executor = LaunchctlExecutor.suite(forwarded: ["FABRIC_SUITE_LAUNCHD": "/private/tmp/run/3/launchd/socket"],
///     root: URL(filePath: "/private/tmp/run/3/B2/root", directoryHint: .isDirectory))
/// ```
package enum LaunchctlExecutor: Sendable, Equatable {
    /// `/bin/launchctl`, started by this process.
    case direct
    /// The acceptance runner, over the Unix socket at this path.
    case runner(socket: URL)
    /// The launch named a runner socket that is not beside its data root: every command fails, so this process loads
    /// no job itself when a runner was meant to.
    case refused

    /// The environment variable that names the runner's socket.
    package static let variable = "FABRIC_SUITE_LAUNCHD"
    /// The longest socket path a Unix socket address holds (`sun_path`, 104 bytes with its terminating zero).
    package static let longestSocketPath = 103

    /// The executor `forwarded` (the launch's suite settings) names for a job whose data root is `root`: the runner
    /// when the variable names an absolute path of at most `longestSocketPath` bytes, without `.` or `..` parts, whose
    /// folder's parent (the run's instance folder) holds `root` strictly inside it; `refused` for any other value;
    /// `direct` without the variable.
    package static func suite(forwarded: [String: String], root: URL) -> LaunchctlExecutor {
        guard let path = forwarded[variable] else {
            return .direct
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.hasPrefix("/"), path.utf8.count <= longestSocketPath, parts.count > 3,
            !parts.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
        else {
            Log.platform.error("the suite's launchd runner socket is not an absolute plain path; no launchctl command runs")
            return .refused
        }
        let instance = parts.dropLast(2).joined(separator: "/") + "/"
        let base = root.path(percentEncoded: false)
        let rootPath = base.hasSuffix("/") ? base : base + "/"
        let rootParts = rootPath.split(separator: "/", omittingEmptySubsequences: true)
        guard rootPath.hasPrefix(instance), rootPath.count > instance.count, !rootParts.contains(where: { $0 == "." || $0 == ".." }) else {
            Log.platform.error("the suite's launchd runner socket is not beside the data root; no launchctl command runs")
            return .refused
        }
        return .runner(socket: URL(filePath: path, directoryHint: .notDirectory))
    }
}

/// The acceptance runner's side of a suite agent job's `launchctl` commands (`LaunchctlExecutor.runner`): one request per
/// connection, `{"command": "<bootstrap|bootout|print>", "label": "<label>", "plist": "<job file>"}` as one JSON line,
/// answered with `{"status": <launchctl's exit status>}`. The runner builds the command's arguments itself and refuses
/// anything but its instance's own label, job file and program (`scripts/acceptance/kit.py`, `LaunchdRunner`).
///
/// ```swift
/// let status = LaunchctlRunner.request(.print, label: label, plist: plist, socket: socket)
/// ```
package enum LaunchctlRunner {
    /// Asks the runner at a socket to run a command for a job's label and file, and returns its status.
    package typealias Ask = @Sendable (_ command: LaunchctlCommand, _ label: String, _ plist: URL, _ socket: URL) -> Int32

    /// The status when the runner could not be asked or gave no usable answer.
    package static let unanswered: Int32 = -1
    /// The longest answer read.
    static let answerLimit = 4096

    /// Asks the runner at `socket` to run `command` for the job `label` whose file is `plist`; returns its status, or
    /// `unanswered`. Blocks the calling thread until the answer, as running `/bin/launchctl` here waits for its exit:
    /// the runner answers once `launchctl` ends, and a connection that cannot be made or that the runner drops (a
    /// runner that ended) ends the wait with `unanswered`.
    package static func request(_ command: LaunchctlCommand, label: String, plist: URL, socket: URL) -> Int32 {
        let path = socket.path(percentEncoded: false)
        guard path.utf8.count <= LaunchctlExecutor.longestSocketPath, let payload = requestLine(command, label: label, plist: plist) else {
            return unanswered
        }
        let answer = Answer()
        let connection = NWConnection(to: .unix(path: path), using: .tcp)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connection.send(
                    content: payload,
                    completion: .contentProcessed { error in
                        if error == nil {
                            receive(on: connection, buffer: Data(), answer: answer)
                        } else {
                            answer.finish(unanswered)
                        }
                    })
            case .waiting, .failed, .cancelled:
                answer.finish(unanswered)
            case .setup, .preparing:
                break
            @unknown default:
                break
            }
        }
        connection.start(queue: DispatchQueue(label: "app.fabric.suite-launchd"))
        let status = answer.wait()
        connection.cancel()
        if status == unanswered {
            Log.platform.error("the suite's launchd runner gave no answer to \(command.rawValue, privacy: .public)")
        }
        return status
    }

    /// The request for `command` on the job `label` whose file is `plist`: one JSON line with sorted keys.
    package static func requestLine(_ command: LaunchctlCommand, label: String, plist: URL) -> Data? {
        let body = ["command": command.rawValue, "label": label, "plist": plist.path(percentEncoded: false)]
        guard var line = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        line.append(UInt8(ascii: "\n"))
        return line
    }

    /// Reads the answer line from `connection` after the bytes in `buffer`.
    private static func receive(on connection: NWConnection, buffer: Data, answer: Answer) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: answerLimit) { data, _, complete, error in
            var buffer = buffer
            if let data {
                buffer.append(data)
            }
            if let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                answer.finish(status(in: buffer[buffer.startIndex..<end]))
            } else if complete || error != nil || buffer.count > answerLimit {
                answer.finish(status(in: buffer))
            } else {
                receive(on: connection, buffer: buffer, answer: answer)
            }
        }
    }

    /// The status of the answer `line`, or `unanswered` when it holds none that fits a process status.
    package static func status(in line: Data) -> Int32 {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let value = object["status"] as? Int,
            let status = Int32(exactly: value)
        else {
            return unanswered
        }
        return status
    }
}

/// The one answer of a request, set once from the connection's queue and waited for by the asking thread.
private final class Answer: Sendable {
    /// The status, once set.
    private let value = Mutex<Int32?>(nil)
    /// Signalled when the status is set.
    private let done = DispatchSemaphore(value: 0)

    /// Sets the status unless one is set already.
    func finish(_ status: Int32) {
        let first = value.withLock { stored in
            guard stored == nil else {
                return false
            }
            stored = status
            return true
        }
        if first {
            done.signal()
        }
    }

    /// The status, once set.
    func wait() -> Int32 {
        done.wait()
        return value.withLock { $0 } ?? LaunchctlRunner.unanswered
    }
}
