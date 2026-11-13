internal import FabricCore
internal import FabricJSON
internal import FabricRuntime

/// The control lines of the host's time and of its place among the hosts of a test (PN 4.4; backbone 3.7, 6.4): the
/// manual clocks (`advanceClock`, `clock`), quiescence (`settle`), relayed signals (`signal`) and the resource census
/// (`census`).
///
/// ```
/// → {"id": 4, "cmd": "advanceClock", "args": {"milliseconds": 300000}}
/// ← {"id": 4, "ok": true, "result": {"continuous": 300000, "suspending": 300000, "nextDeadline": 300000,
///    "nextDeadlineClock": "suspending", "sleepers": 3, "running": [], "exchangesInFlight": 1}}
/// → {"id": 5, "cmd": "settle", "args": {"untilExchanges": 0}}
/// ```
///
/// Every event the advance caused is written before its answer, so the answer is the test's synchronization point.
extension HostController {
    /// Moves the manual clocks: `{"milliseconds": 600000}` is awake time (both clocks), with `"asleep": true` it is
    /// machine sleep (only the continuous clock). The due sleepers wake one at a time in deadline order, each followed by
    /// quiescence, and the answer is the reading once the host is quiescent.
    ///
    /// With `"untilOutside": true` the advance goes deadline by deadline and stops after the first wake that started or
    /// ended an exchange or posted a signal (`HostQuiescence.advanceAlone`); the answer's `advanced` says how far, in
    /// whole milliseconds, the clocks moved.
    func advanceClock(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let milliseconds = try arguments.required(Int64.self, "milliseconds", of: "advanceClock")
        guard milliseconds >= 0 else {
            throw .badRequest("advanceClock moves the clocks forward only")
        }
        let asleep = try arguments.optional(Bool.self, "asleep", of: "advanceClock") == true
        let quiescence = try manualClock(for: "advanceClock")
        guard try arguments.optional(Bool.self, "untilOutside", of: "advanceClock") == true else {
            try await quiescence.advance(by: .milliseconds(milliseconds), asleep: asleep)
            return quiescence.reading
        }
        let output = output
        let advanced = try await quiescence.advanceAlone(by: .milliseconds(milliseconds), asleep: asleep) {
            output.eventCount(named: "signal")
        }
        guard case .object(var reading) = quiescence.reading else {
            return quiescence.reading
        }
        reading["advanced"] = .number(JSONNumber(HostDurations.milliseconds(of: advanced)))
        return .object(reading)
    }

    /// The reading of the manual clocks, without moving them or waiting for anything.
    func clock() throws(ControlFailure) -> JSONValue {
        try manualClock(for: "clock").reading
    }

    /// Answers once the host is quiescent after an outside stimulus (a response, a relayed signal, a line), and with
    /// `{"untilExchanges": n}` once the coordinator also has exactly `n` exchanges on the wire (`HostQuiescence`); the
    /// answer's `exchangesInFlight` is the count read while the host stayed settled.
    func settle(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let target = try arguments.optional(Int64.self, "untilExchanges", of: "settle")
        if let target, target < 0 {
            throw .badRequest("settle's untilExchanges is a count of exchanges")
        }
        return try await manualClock(for: "settle").settledReading(untilExchanges: target.map { Int(clamping: $0) })
    }

    /// Delivers `{"signal": "storeCommitted", "account": "…"}`, which another host of the root posted as a `signal`
    /// event, to this host's subscribers: `{"delivered": true}`, or `false` when the host ignores yield requests and this
    /// is one.
    func signal(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        let code = try arguments.required(String.self, "signal", of: "signal")
        let account = try arguments.optional(AccountKey.self, "account", of: "signal")
        guard let signal = SignalCode.signal(code: code, account: account) else {
            throw .badRequest("signal \(code) is unknown or needs an account")
        }
        switch environment.platformSignals.relayed(signal) {
        case .delivered: return ["delivered": true]
        case .dropped: return ["delivered": false]
        case .refused: throw .hostFailure("signal needs --signals relay")
        }
    }

    /// The host's resource census (backbone 6.4): `{"counts": {"liveTasks": n, "live(net.inFlight)": n, …}, "peaks":
    /// {"net.responseBody": bytes, …}}`, each measure by its name. A leak check reads it before and after N operations
    /// or N simulated hours and compares the counts exactly.
    func census() -> JSONValue {
        let snapshot = environment.runtime.resources.snapshot()
        let counts = snapshot.counts.sorted { $0.key < $1.key }.map { entry in
            JSONObject.Member(key: JSONKey(entry.key.description), value: .number(JSONNumber(Int64(entry.value))))
        }
        let peaks = snapshot.peaks.sorted { $0.key < $1.key }.map { entry in
            JSONObject.Member(key: JSONKey(entry.key.description), value: .number(JSONNumber(Int64(entry.value))))
        }
        return ["counts": .object(JSONObject(members: counts)), "peaks": .object(JSONObject(members: peaks))]
    }

    /// The quiescence of the manual clocks, or the refusal of `command` on the system clocks.
    private func manualClock(for command: String) throws(ControlFailure) -> HostQuiescence {
        guard let quiescence = environment.quiescence else {
            throw .hostFailure("\(command) needs --clock manual")
        }
        return quiescence
    }
}
