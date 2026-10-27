internal import FabricCore
internal import FabricJSON
internal import FabricNet
internal import FabricNotify
internal import FabricRuntime
internal import FabricTestDoubles
internal import os

/// The control lines that drive the host's simulated machine: input idle, clock jumps, operating-system events, the
/// shared permission, user dismissals and the keychain's availability (PN 4.3 rows "Sleep and wake", "Presenter
/// permission states", "Clock jumps"), and the reconciler's settlement, which tells a test when such a change can no
/// longer reach a pass that an earlier trigger began (PN 4.4).
extension HostController {
    /// Sets the system-wide input idle time: `{"seconds": 30}` fixes it, `{"seconds": 0, "growWithClock": true}` lets it
    /// grow with the host's suspending clock from that value.
    func idle(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        let seconds = try arguments.required(Int64.self, "seconds", of: "idle")
        let idle = Duration.seconds(seconds)
        if try arguments.optional(Bool.self, "growWithClock", of: "idle") == true {
            environment.idle.grow(from: idle)
        } else {
            environment.idle.fix(idle)
        }
        return [:]
    }

    /// Jumps the host's clocks: `{"milliseconds": 600000}` is awake time (both clocks), with `"asleep": true` it is
    /// machine sleep (only the continuous clock).
    func advanceClock(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        let milliseconds = try arguments.required(Int64.self, "milliseconds", of: "advanceClock")
        guard milliseconds >= 0 else {
            throw .badRequest("advanceClock moves the clocks forward only")
        }
        if try arguments.optional(Bool.self, "asleep", of: "advanceClock") == true {
            environment.time.sleepMachine(for: .milliseconds(milliseconds))
        } else {
            environment.time.advanceAwake(by: .milliseconds(milliseconds))
        }
        return ["continuous": .number(JSONNumber(HostDurations.milliseconds(of: environment.time.continuous.now.offset)))]
    }

    /// Whether the owner's reconciler of `account` has nothing to do until a new trigger (`ReconcilerSettlement`):
    /// `{"state": "settled", "timedPassInMilliseconds": 297950}` or `{"state": "working"}`. A settled reconciler's
    /// passes for every earlier trigger and commit have ended, so a test that changes what the next pass would do (the
    /// permission, PN-S4) knows no pass begun before the change can still act on it; the timed pass (the safety pass,
    /// or a waiting row's staleness) is the one pass a clock jump of at least that much awake time would start.
    func reconciler(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "reconciler")
        let owner = try await owned(account, for: "reconciler")
        switch await owner.reconcilerSettlement() {
        case .working:
            return ["state": "working"]
        case .settled(let timedPassIn):
            return ["state": "settled", "timedPassInMilliseconds": .number(JSONNumber(HostDurations.milliseconds(of: timedPassIn)))]
        }
    }

    /// The host's own physical footprint, read in-process (`OwnFootprint`): `{"bytes": …, "lifetimeMaximum": …,
    /// "heapInUse": …}`, the maximum folded with every footprint the host has read, so it is never below `bytes` and
    /// never falls between two answers (PN 4.4; CR-W13-6). A soak samples it instead of inspecting the host from
    /// outside (PN-S28c). `heapInUse` is the live malloc heap (`OwnHeap`), which shows memory left behind per control
    /// line that the footprint hides while the allocator's free space absorbs it (CR-W13-14).
    func footprint() throws(ControlFailure) -> JSONValue {
        let reading: OwnFootprintReading
        do throws(OwnFootprintFailure) {
            reading = try OwnFootprint.read()
        } catch {
            throw .hostFailure("the footprint could not be read: \(error)")
        }
        return [
            "bytes": .number(JSONNumber(Int64(clamping: reading.current))),
            "lifetimeMaximum": .number(JSONNumber(Int64(clamping: reading.lifetimeMaximum))),
            "heapInUse": .number(JSONNumber(OwnHeap.bytesInUse())),
        ]
    }

    /// Delivers an operating-system event to the runtime.
    func deliver(_ event: SystemEvent) -> JSONValue {
        environment.events.deliver(event)
        return [:]
    }

    /// A path change: `{"interface": "en0"}` is a satisfied path through it, `{}` an unsatisfied one.
    func path(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        guard let interface = try arguments.optional(String.self, "interface", of: "path") else {
            return deliver(.path(.unsatisfied))
        }
        return deliver(.path(.satisfied(PrimaryInterface(name: interface))))
    }

    /// Sets the one permission of the root's notification center.
    func setAuthorization(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        let text = try arguments.required(String.self, "value", of: "setAuthorization")
        guard let value = AuthorizationName.value(of: text) else {
            throw .badRequest("setAuthorization has an unknown value \(text)")
        }
        do throws(CenterJournalError) {
            try environment.center.setAuthorization(value)
        } catch {
            throw .hostFailure("the notification center could not be written")
        }
        return [:]
    }

    /// The user removes a delivered notification from the shared center.
    func dismiss(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        let text = try arguments.required(String.self, "identifier", of: "dismiss")
        let identifier: NotificationIdentifier
        do {
            identifier = try NotificationIdentifier(text)
        } catch {
            throw .badRequest("dismiss has a malformed identifier")
        }
        do throws(CenterJournalError) {
            try environment.center.dismiss(identifier)
        } catch {
            throw .hostFailure("the notification center could not be written")
        }
        return [:]
    }

    /// Locks (`{"state": "locked"}`) or unlocks this host's view of the shared keychain.
    func keychain(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        switch try arguments.required(String.self, "state", of: "keychain") {
        case "locked": environment.keychain.set(.locked)
        case "unlocked": environment.keychain.set(.unlocked)
        case "awaitingUser": environment.keychain.set(.awaitingUser)
        default: throw .badRequest("keychain state is locked, unlocked or awaitingUser")
        }
        return [:]
    }

    /// Logs `text` once at `debug` with `.private` privacy: the control canary of the secrets audit (backbone 7.6,
    /// BB-A17). The audit reads the run's entries back and must find it, which proves that the audit bundle's
    /// `OSLogPreferences` persisted debug entries and private data for these processes, so finding no secret means
    /// something.
    func logCanary(_ arguments: JSONView) throws(ControlFailure) -> JSONValue {
        let text = try arguments.required(String.self, "text", of: "logCanary")
        Log.platform.debug("secrets audit canary \(text, privacy: .private)")
        return [:]
    }
}
