internal import FabricJSON

/// A `FabricHost` process on `--clock manual --signals relay` as a `Timeline` drives it: over its control channel
/// (PN 4.4).
///
/// ```
/// → {"id": 4, "cmd": "settle", "args": {}}
/// ← {"id": 4, "ok": true, "result": {"continuous": 0, "suspending": 0, "nextDeadline": 30000, ..., "exchangesInFlight": 1}}
/// ← {"event": "signal", "data": {"signal": "yieldRequested", "account": "…"}}
/// → {"id": 5, "cmd": "signal", "args": {"signal": "yieldRequested", "account": "…"}}
/// ```
///
/// The host writes every event a stimulus caused before the answer of the `settle` or `advanceClock` line that waited
/// for it, and the channel reads its output in order, so a signal the host posted while settling is among
/// `postedSignals()` once that answer has arrived.
package struct ManualHostChannel: TimelineHost {
    /// The host's name in failures.
    package let name: String
    /// The data root the host runs on.
    package let signalScope: String
    /// The host's control channel.
    private let peer: JSONLinePeer

    /// The host behind `peer`, named `name`, on the root `signalScope`.
    package init(name: String, peer: JSONLinePeer, signalScope: String) {
        self.name = name
        self.peer = peer
        self.signalScope = signalScope
    }

    /// Whether the host's process has ended.
    package var hasEnded: Bool {
        peer.process.exit != nil
    }

    /// `settle` with no exchange count: answers once the host is settled.
    package func settle() async throws(HarnessFailure) -> HostClockReading {
        try HostClockReading(answer: try await peer.send("settle", [:]), of: name)
    }

    /// `advanceClock` by `duration`, in whole milliseconds.
    package func advanceClock(by duration: Duration, asleep: Bool) async throws(HarnessFailure) -> HostClockReading {
        let arguments: JSONValue = ["milliseconds": .number(JSONNumber(duration.wholeMilliseconds)), "asleep": .bool(asleep)]
        return try HostClockReading(answer: try await peer.send("advanceClock", arguments), of: name)
    }

    /// `advanceClock` by `duration` with `untilOutside`: the answer's `advanced` and reading.
    package func advanceAlone(by duration: Duration, asleep: Bool) async throws(HarnessFailure) -> HostAdvance {
        let arguments: JSONValue = [
            "milliseconds": .number(JSONNumber(duration.wholeMilliseconds)), "asleep": .bool(asleep), "untilOutside": true,
        ]
        let answer = try await peer.send("advanceClock", arguments)
        let advanced: Int64
        do {
            advanced = try answer.decode(Int64.self, at: "advanced")
        } catch {
            throw .malformed(what: "\(name)'s advance", reason: "\(error)")
        }
        return HostAdvance(advanced: .milliseconds(advanced), reading: try HostClockReading(answer: answer, of: name))
    }

    /// The host's `signal` events so far; one without a code is not a signal the host posted and is left out.
    package func postedSignals() -> [RelayedSignal] {
        peer.events(named: "signal").compactMap { event in
            guard let code = try? event.data.decode(String.self, at: "signal") else {
                return nil
            }
            return RelayedSignal(code: code, account: try? event.data.decode(String.self, at: "account"))
        }
    }

    /// The `signal` line of `signal`.
    package func deliver(_ signal: RelayedSignal) async throws(HarnessFailure) {
        var arguments: JSONObject = ["signal": .string(signal.code)]
        if let account = signal.account {
            arguments["account"] = .string(account)
        }
        _ = try await peer.send("signal", .object(arguments))
    }
}
