internal import FabricCore
internal import FabricStore
internal import FabricWork
internal import Synchronization

/// The in-memory side of the bounded waits of `prepareShares` (EI 1.17; E9: in-memory deadlines use the
/// continuous clock): when each send started waiting for device lists and Olm sessions, the claims it issued,
/// the claims issued per device in this process, and the `m.no_olm` notices to deferred recipients, which no
/// share row names.
///
/// Nothing here is persisted. After a relaunch a waiting send starts its bounds again and claims once more,
/// which costs one more bounded wait, never a lost share: the share rows and intents are in the store.
///
/// ```swift
/// let waited = registry.elapsed(.deviceLists, of: send)      // starts the clock on first sight
/// if waited < bounds.deviceLists { return .waiting(...) }
/// ```
final class ShareWaitRegistry: Sendable {
    /// How long a device whose claim found no key waits before the next send claims again (EI 1.15).
    static let reclaimInterval = Duration.seconds(3_600)

    /// Elapsed time on the injected continuous clock.
    private let clock: OpenedClock
    /// The waits, claims and notices.
    private let state = Mutex(RegistryState())

    /// A registry measuring on `clock`.
    init(clock: OpenedClock) {
        self.clock = clock
    }

    /// How long `send` has waited in `phase`; the first call starts the wait.
    func elapsed(_ phase: WaitPhase, of send: IntentID) -> Duration {
        let now = clock.elapsed()
        return state.withLock { state in
            let start = state.sends[send, default: SendWaits()].starts[phase] ?? now
            state.sends[send, default: SendWaits()].starts[phase] = start
            return now - start
        }
    }

    /// How long `send` has waited in `phase` in time online: `online` is the process's time online so far (it does not
    /// move while the Mac has no network path), or nil where nobody follows the path, when all time counts. The first
    /// call starts the wait.
    func onlineElapsed(_ phase: WaitPhase, of send: IntentID, online: Duration?) -> Duration {
        guard let online else {
            return elapsed(phase, of: send)
        }
        return state.withLock { state in
            let start = state.sends[send, default: SendWaits()].onlineStarts[phase] ?? online
            state.sends[send, default: SendWaits()].onlineStarts[phase] = start
            return online - start
        }
    }

    /// The claims `send` issued.
    func claims(of send: IntentID) -> SendClaims {
        state.withLock { $0.sends[send]?.claims ?? .notIssued }
    }

    /// Records that `send` issued `claims`.
    func noteClaims(_ claims: [IntentID], for send: IntentID) {
        state.withLock { $0.sends[send, default: SendWaits()].claims = .issued(claims) }
    }

    /// Records that `devices` were claimed now.
    func recordClaims(devices: [DeviceAddress]) {
        let now = clock.elapsed()
        state.withLock { state in
            for device in devices {
                state.claimedAt[device] = now
            }
        }
    }

    /// Whether `device` was claimed in this process less than the reclaim interval ago.
    func recentlyClaimed(_ device: DeviceAddress) -> Bool {
        let now = clock.elapsed()
        return state.withLock { state in
            state.claimedAt[device].map { now - $0 < Self.reclaimInterval } ?? false
        }
    }

    /// Records the notice intents to deferred recipients of `session`.
    func recordDeferredNotices(_ notices: [IntentID], session: MegolmSessionId) {
        guard !notices.isEmpty else {
            return
        }
        state.withLock { $0.deferredNotices[session, default: []].append(contentsOf: notices) }
    }

    /// The notice intents to deferred recipients of `session`.
    func deferredNotices(of session: MegolmSessionId) -> [IntentID] {
        state.withLock { $0.deferredNotices[session] ?? [] }
    }

    /// Keeps only `live` of `session`'s deferred notices; the others completed and are forgotten.
    func retainDeferredNotices(_ live: [IntentID], session: MegolmSessionId) {
        state.withLock { state in
            state.deferredNotices[session] = live.isEmpty ? nil : live
        }
    }

    /// Forgets `send`: its shares are ready, blocked or no longer encrypted.
    func finish(_ send: IntentID) {
        _ = state.withLock { $0.sends.removeValue(forKey: send) }
    }
}

/// The bounded phases of `prepareShares`.
enum WaitPhase: Sendable, Hashable {
    /// Waiting for device lists.
    case deviceLists
    /// Waiting for Olm sessions.
    case olmSessions
    /// Waiting for any answer of the server, which tells its time.
    case serverTime
    /// Waiting for the identity gate.
    case identityGate
    /// Waiting for a room expected encrypted to show its encryption and invitations (DC's `SendGate`).
    case roomState
    /// Waiting, at `encrypt`, for the key shares the send depends on to settle (UNSTABLE-10).
    case shareSettlement
}

/// Whether a send issued its claims.
enum SendClaims: Sendable, Equatable {
    /// No claim yet.
    case notIssued
    /// These claim intents.
    case issued([IntentID])
}

/// One send's waits.
private struct SendWaits: Sendable {
    /// When each phase started, on the registry's elapsed clock.
    var starts: [WaitPhase: Duration] = [:]
    /// When each phase that counts only time online started, on the process's online time.
    var onlineStarts: [WaitPhase: Duration] = [:]
    /// The claims the send issued.
    var claims = SendClaims.notIssued
}

/// Everything the registry holds.
private struct RegistryState: Sendable {
    /// Waits per send.
    var sends: [IntentID: SendWaits] = [:]
    /// When each device was last claimed, on the elapsed clock.
    var claimedAt: [DeviceAddress: Duration] = [:]
    /// Notices to deferred recipients per session.
    var deferredNotices: [MegolmSessionId: [IntentID]] = [:]
}
