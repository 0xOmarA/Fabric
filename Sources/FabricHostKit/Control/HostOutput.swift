internal import FabricCore
internal import FabricJSON
internal import Foundation
internal import Synchronization

/// The host's standard output: one JSON document per line, in the JSON-lines shape of the harness's counterparts (ES
/// 1.13.2), so a test drives a host with `JSONLinePeer` like any peer.
///
/// ```
/// ← {"id": 3, "ok": true, "result": {..., "exchangesInFlight": 1}}
/// ← {"id": 4, "ok": false, "error": {"kind": "bad_request", "message": "...", "exchangesInFlight": 0}}
/// ← {"event": "ownership", "data": {"account": "...", "state": "owning", "generation": 7, "at": 1234}}
/// ```
///
/// Lines are written whole under one lock, so events from concurrent tasks never interleave. Every answer carries
/// `exchangesInFlight`, which a timeline sums across the hosts of a test (PN 4.4): the count the command read itself
/// when its result states one (`settle` reads it while the host stayed settled), else the coordinator's exchanges on
/// the wire when the answer was written. A count read at the write would undo `settle`'s: a response that arrived in
/// between shows its exchange gone while its caller is still applying it, and the timeline would read that busy host
/// as settled (2026-11-13). Every event carries `at`, the real milliseconds since the host started (a `Stopwatch`
/// reading): it orders the events of one host in a transcript and is never an input to a decision or an assertion,
/// which read the host's clocks through `clock` and `advanceClock` instead (owner decision 18). Each
/// line is also written to standard error, which the harness keeps in the host's log file, so a failed test's
/// transcript survives the test process's memory.
final class HostOutput: Sendable {
    /// Serializes writes, and counts the events written by name.
    private let lock = Mutex([String: Int]())
    /// Real time since the host started, for the transcript's `at`.
    private let start = Stopwatch.start()
    /// Where the lines go.
    private let sink: any OutputSink

    /// An output on standard output and standard error, the process's.
    init() {
        sink = StandardStreams()
    }

    /// An output into `sink`: FabricHostTests read a composed host's answers and events from one.
    init(sink: any OutputSink) {
        self.sink = sink
    }

    /// Writes a successful answer to command `id`, stating `exchangesInFlight` in an object result that does not state
    /// its own.
    func answer(_ id: Int64, _ result: JSONValue, exchangesInFlight: Int) {
        var stated = result
        if case .object(var members) = result, members["exchangesInFlight"] == nil {
            members["exchangesInFlight"] = .number(JSONNumber(Int64(exchangesInFlight)))
            stated = .object(members)
        }
        write(["id": .number(JSONNumber(id)), "ok": true, "result": stated])
    }

    /// Writes a failed answer to command `id`, stating `exchangesInFlight` in the error.
    func failure(_ id: Int64?, _ failure: ControlFailure, exchangesInFlight: Int) {
        let identifier: JSONValue = id.map { .number(JSONNumber($0)) } ?? .null
        write([
            "id": identifier, "ok": false,
            "error": [
                "kind": .string(failure.kind), "message": .string(failure.message),
                "exchangesInFlight": .number(JSONNumber(Int64(exchangesInFlight))),
            ],
        ])
    }

    /// Writes an event named `name` with `data`, stamped with the host's clock.
    func event(_ name: String, _ data: JSONObject = JSONObject()) {
        var stamped = data
        stamped["at"] = .number(JSONNumber(elapsedMilliseconds))
        let line: JSONValue = ["event": .string(name), "data": .object(stamped)]
        lock.withLock { counts in
            sink.write(line: line)
            counts[name, default: 0] &+= 1
        }
    }

    /// How many events named `name` were written so far: an advance that stops at the host's first outside effect
    /// compares the count of `signal` events, each a post to the other hosts (`HostQuiescence.advanceAlone`).
    func eventCount(named name: String) -> Int {
        lock.withLock { $0[name, default: 0] }
    }

    /// Real milliseconds since the host started, for the transcript only.
    var elapsedMilliseconds: Int64 {
        HostDurations.milliseconds(of: start.elapsed().reported)
    }

    /// Writes one line.
    private func write(_ value: JSONValue) {
        lock.withLock { _ in
            sink.write(line: value)
        }
    }
}

/// Where a host's output lines go, one JSON document per call, under the output's lock.
protocol OutputSink: Sendable {
    /// Writes one line.
    func write(line: JSONValue)
}

/// The process's standard output, each line also on standard error for the harness's log file.
private struct StandardStreams: OutputSink {
    /// Writes `line` with its newline to both streams.
    func write(line: JSONValue) {
        let bytes = Data(line.encoded() + [UInt8(ascii: "\n")])
        try? FileHandle.standardOutput.write(contentsOf: bytes)
        try? FileHandle.standardError.write(contentsOf: bytes)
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

    /// The whole milliseconds of a non-negative `duration`, rounded up: an advance of that many milliseconds reaches a
    /// deadline `duration` away, which a truncated count would stop short of.
    static func millisecondsReaching(_ duration: Duration) -> Int64 {
        let attoseconds = duration.attoseconds
        let whole = attoseconds / 1_000_000_000_000_000
        let rest = attoseconds % 1_000_000_000_000_000
        return Int64(clamping: rest > 0 ? whole + 1 : whole)
    }
}
