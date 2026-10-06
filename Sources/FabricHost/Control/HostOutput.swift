internal import FabricJSON
internal import Foundation
internal import Synchronization

/// The host's standard output: one JSON document per line, in the JSON-lines shape of the harness's counterparts (ES
/// 1.13.2), so a test drives a host with `JSONLinePeer` like any peer.
///
/// ```
/// ← {"id": 3, "ok": true, "result": {...}}
/// ← {"id": 4, "ok": false, "error": {"kind": "bad_request", "message": "..."}}
/// ← {"event": "ownership", "data": {"account": "...", "state": "owning", "generation": 7, "at": 1234}}
/// ```
///
/// Lines are written whole under one lock, so events from concurrent tasks never interleave. Every event carries
/// `at`, the milliseconds since the host started on its own continuous clock, which orders events of one host. Each
/// line is also written to standard error, which the harness keeps in the host's log file, so a failed test's
/// transcript survives the test process's memory.
final class HostOutput: Sendable {
    /// Serializes writes.
    private let lock = Mutex(())
    /// When the host started.
    private let start = ContinuousClock.now

    /// An output on standard output.
    init() {}

    /// Writes a successful answer to command `id`.
    func answer(_ id: Int64, _ result: JSONValue) {
        write(["id": .number(JSONNumber(id)), "ok": true, "result": result])
    }

    /// Writes a failed answer to command `id`.
    func failure(_ id: Int64?, _ failure: ControlFailure) {
        let identifier: JSONValue = id.map { .number(JSONNumber($0)) } ?? .null
        write(["id": identifier, "ok": false, "error": ["kind": .string(failure.kind), "message": .string(failure.message)]])
    }

    /// Writes an event named `name` with `data`, stamped with the host's clock.
    func event(_ name: String, _ data: JSONObject = JSONObject()) {
        var stamped = data
        stamped["at"] = .number(JSONNumber(elapsedMilliseconds))
        write(["event": .string(name), "data": .object(stamped)])
    }

    /// Milliseconds since the host started.
    var elapsedMilliseconds: Int64 {
        HostDurations.milliseconds(of: start.duration(to: ContinuousClock.now))
    }

    /// Writes one line.
    private func write(_ value: JSONValue) {
        let line = Data(value.encoded() + [UInt8(ascii: "\n")])
        lock.withLock { _ in
            try? FileHandle.standardOutput.write(contentsOf: line)
            try? FileHandle.standardError.write(contentsOf: line)
        }
    }
}

/// Why a control line failed; the answer's `error` object.
struct ControlFailure: Error, Sendable, Equatable {
    /// The machine-readable class (`bad_request`, `unknown_command`, `host_failure`).
    let kind: String
    /// What went wrong, for the test's failure message.
    let message: String

    /// The line was not a command or its arguments were malformed.
    static func badRequest(_ message: String) -> ControlFailure {
        ControlFailure(kind: "bad_request", message: message)
    }

    /// The command is not one the host knows.
    static func unknownCommand(_ name: String) -> ControlFailure {
        ControlFailure(kind: "unknown_command", message: "unknown command \(name)")
    }

    /// The command was understood but could not be carried out.
    static func hostFailure(_ message: String) -> ControlFailure {
        ControlFailure(kind: "host_failure", message: message)
    }
}

/// Whole milliseconds of durations, the unit of control lines and events.
enum HostDurations {
    /// The whole milliseconds of `duration`, truncated toward zero and clamped to the `Int64` range.
    static func milliseconds(of duration: Duration) -> Int64 {
        Int64(clamping: duration.attoseconds / 1_000_000_000_000_000)
    }
}
