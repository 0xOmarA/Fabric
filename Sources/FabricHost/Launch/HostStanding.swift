internal import FabricCore
internal import FabricJSON
internal import FabricRuntime
internal import FabricStore

/// The agent host's standing over background delivery (PN 1.2.4 as the host models it, PN-S56): the user's
/// `BackgroundDeliveryPreference` in `registry.sqlite`, re-read at start and on every `agentStatusChanged` or
/// `accountsChanged`.
///
/// | Preference | Before the runtime runs | While it runs |
/// |---|---|---|
/// | `on` (or no row) | the runtime starts | nothing changes |
/// | `off`, or a code this build does not know | `dormant`: nothing is owned, synced or posted until a re-read says `on` | the host quits, as the agent whose job the app unregisters ends (F-PN4, F-PN24) |
/// | unreadable | stays as it is | nothing changes |
///
/// A host has no bundle and no launchd job, so of `AgentStanding`'s rule only the preference applies: there is no
/// registration stamp to compare (`notTheRegisteredCopy`), and an agent host without accounts runs so a `provision`
/// line can sign one in (`noAccounts`). A host started while the preference is off is the agent "started by hand": its
/// self-unregistration would remove no job of its own, so it idles dormant instead of ending. The `dormant` event
/// names the reason once per dormancy.
///
/// ```
/// ← {"event": "dormant", "data": {"reason": "userTurnedOff", "at": 40}}
/// ```
struct HostStanding: Sendable {
    /// The preference.
    let preferences: DevicePreferences
    /// The other hosts' signals as they arrive.
    let platform: HostSignals
    /// Where events go.
    let output: HostOutput

    /// Waits until background delivery is wanted (`started`), or until `quit` is notified first (`quitting`). The two
    /// watchers are tracked children of the caller's activity.
    func waitUntilWanted(quit: WakeSignal) async -> StandingWait {
        let changes = platform.incoming()
        let wake = WakeSignal()
        return await withTrackedTaskGroup(in: Activity.current, of: Void.self) { group in
            group.addTask("host.standing.signals") {
                for await signal in changes where Self.mayChangeStanding(signal) {
                    wake.notify()
                }
            }
            group.addTask("host.standing.quit") {
                await quit.wait(since: 0)
                wake.notify()
            }
            defer { group.cancelAll() }
            var reported = false
            while true {
                let generation = wake.generation
                if quit.generation > 0 {
                    return .quitting
                }
                switch await read() {
                case .wanted:
                    return .started
                case .dormant:
                    if !reported {
                        report()
                        reported = true
                    }
                case .unreadable:
                    break
                }
                await wake.wait(since: generation)
            }
        }
    }

    /// Follows `signals` while the runtime runs; returns once a re-read finds background delivery switched off (the
    /// caller then quits), or when the stream ends.
    func watchWhileRunning(_ signals: TrackedStream<ProcessSignal>) async -> RunningStanding {
        for await signal in signals where Self.mayChangeStanding(signal) {
            if case .dormant = await read() {
                report()
                return .switchedOff
            }
        }
        return .unchanged
    }

    /// The preference now.
    private func read() async -> PreferenceStanding {
        do {
            switch try await preferences.backgroundDelivery() {
            case .known(.on): return .wanted
            case .known(.off), .unrecognized: return .dormant
            }
        } catch {
            return .unreadable
        }
    }

    /// Reports the dormancy.
    private func report() {
        output.event("dormant", JSONObject(members: [JSONObject.Member(key: "reason", value: "userTurnedOff")]))
    }

    /// Whether `signal` may follow a change of the preference or the account set (PN 1.2.4's re-read triggers).
    private static func mayChangeStanding(_ signal: ProcessSignal) -> Bool {
        switch signal {
        case .agentStatusChanged, .accountsChanged: true
        case .storeCommitted, .commandsSubmitted, .yieldRequested, .ownershipReleased, .activationRequested, .sealingAccessRequested,
            .logExportRequested:
            false
        }
    }
}

/// How waiting for the standing ended.
enum StandingWait: Sendable, Equatable {
    /// Background delivery is wanted: the runtime starts.
    case started
    /// The host quits before it was wanted.
    case quitting
}

/// How watching the running host's standing ended.
enum RunningStanding: Sendable, Equatable {
    /// The preference was switched off: the host quits.
    case switchedOff
    /// The signals ended without a change.
    case unchanged
}

/// The preference as one read found it.
private enum PreferenceStanding {
    /// `on`.
    case wanted
    /// `off` or unknown.
    case dormant
    /// `registry.sqlite` could not be read.
    case unreadable
}
