package import FabricAPI
package import FabricCore
internal import os

/// On-demand presence reads (DC 12.1, `presence.md`): "clients can fetch up to date last active times by explicitly
/// requesting the presence for a given user", which the Details header and member rows do when they show someone whose
/// presence sync has not reported (or reported long ago).
///
/// A read is `GET /presence/{userId}/status` on the independent lane, written nowhere: its answer merges into the
/// lease's `EphemeralState` only when it was asked after the map's entry arrived, so a slower read never hides a newer
/// sync report (`EphemeralState.merge(fetched:for:)`), and `last_active_ago` is turned into an instant against the
/// moment the read was asked. Reads are single-flight per user: a second caller while one runs waits for the same
/// answer. Guests do not use presence (owner decision 13, PN 10), so the runtime composes no reads for a guest.
///
/// ```swift
/// let reads = PresenceReads(sender: sender, account: key, ephemeral: state, time: time)
/// _ = await reads.refresh(alice)
/// let alicePresence = state.snapshot().presence[alice]
/// ```
package actor PresenceReads {
    /// The account's request path.
    private let sender: any RequestSender
    /// The account's scope.
    private let scope: RequestScope
    /// The lease's maps.
    private let ephemeral: EphemeralState
    /// The clock that dates each read's asking.
    private let time: TimeSource
    /// The callers waiting for each user's read under way, besides the one reading.
    private var inFlight: [UserId: [TrackedResumer<PresenceReadOutcome, Never>]] = [:]
    /// How many callers wait for each user's read under way, its reader included.
    private var callers: [UserId: Int] = [:]
    /// Callers of `awaitCallers` waiting for a number of callers.
    private var callerWaiters: [PresenceCallerWaiter] = []
    /// The reads each user's presence was asked with so far, one per request this lease made (a caller that joined a
    /// read under way made none).
    private var sent: [UserId: Int] = [:]

    /// Reads for `account` through `sender`, merging into `ephemeral`, dated by `time`.
    package init(sender: any RequestSender, account: AccountKey, ephemeral: EphemeralState, time: TimeSource) {
        self.sender = sender
        scope = .account(account)
        self.ephemeral = ephemeral
        self.time = time
    }

    /// Reads `user`'s presence from the server, or joins the read already under way for them; `askedAnew` always sends
    /// a read of its own, whose answer the server built after this call (a caller that must know what the server holds
    /// since something it did, such as a `/sync` that set presence).
    package func refresh(_ user: UserId, joining: PresenceReadJoining = .joiningAnyUnderWay) async -> PresenceReadOutcome {
        if case .askedAnew = joining {
            sent[user, default: 0] += 1
            return await Self.read(user, asked: time.continuousNow, sender: sender, scope: scope, into: ephemeral)
        }
        if inFlight[user] != nil {
            joined(user)
            return await TrackedContinuation.wait { (resumer: TrackedResumer<PresenceReadOutcome, Never>) in
                inFlight[user, default: []].append(resumer)
            }
        }
        inFlight[user] = []
        joined(user)
        sent[user, default: 0] += 1
        let outcome = await Self.read(user, asked: time.continuousNow, sender: sender, scope: scope, into: ephemeral)
        let waiting = inFlight.removeValue(forKey: user) ?? []
        callers[user] = nil
        for resumer in waiting {
            resumer.resume(returning: outcome)
        }
        return outcome
    }

    /// How many reads of `user`'s presence this lease asked the server for (tests and diagnostics): every caller's read,
    /// whatever surface or follower asked, a joined one not counted. A request the transport resent by itself is one
    /// read here, though a listener on the wire sees two.
    package func readsSent(of user: UserId) -> Int {
        sent[user, default: 0]
    }

    /// Returns once at least `count` callers wait for `user`'s read under way (tests see a second caller join).
    package func awaitCallers(atLeast count: Int, of user: UserId) async {
        guard callers[user, default: 0] < count else {
            return
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            callerWaiters.append(PresenceCallerWaiter(user: user, count: count, resumer: resumer))
        }
    }

    /// Counts a caller of `user`'s read and wakes the waiters it satisfies.
    private func joined(_ user: UserId) {
        let count = callers[user, default: 0] &+ 1
        callers[user] = count
        let reached = callerWaiters.filter { $0.user == user && $0.count <= count }
        callerWaiters.removeAll { $0.user == user && $0.count <= count }
        for waiter in reached {
            waiter.resumer.resume(returning: ())
        }
    }

    /// One read and its merge.
    private static func read(
        _ user: UserId, asked: ContinuousClock.Instant, sender: any RequestSender, scope: RequestScope, into ephemeral: EphemeralState
    ) async -> PresenceReadOutcome {
        let answer: GetPresenceResponse
        do throws(NetworkFailure) {
            answer = try await sender.read(
                GetPresence(userId: user), scope: scope, options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: TraceID.random()))
            ).value
        } catch .rejected(.forbidden, _) {
            Log.sync.notice("the server refused a presence read")
            return .refused
        } catch {
            Log.sync.notice("a presence read failed: \(cases: error)")
            return .unavailable
        }
        let report = PresenceReport(
            state: answer.presence.wireValue, currentlyActive: answer.currentlyActive,
            lastActive: LastActivity(ago: answer.lastActiveAgo, receivedAt: asked), statusMessage: PresenceReport.message(answer.statusMsg),
            displayName: nil, avatarURL: nil, received: asked)
        switch ephemeral.merge(fetched: report, for: user) {
        case .merged: return .merged
        case .olderThanKnown: return .olderThanKnown
        }
    }
}

/// Whether an on-demand presence read may join one under way for the same user.
package enum PresenceReadJoining: Sendable, Equatable {
    /// It joins a read under way, whose answer may predate the call.
    case joiningAnyUnderWay
    /// It sends a read of its own.
    case askedAnew
}

/// How an on-demand presence read ended.
package enum PresenceReadOutcome: Sendable, Equatable {
    /// The answer replaced the user's entry.
    case merged
    /// A report that arrived after the read was asked is kept.
    case olderThanKnown
    /// The server could not be read now; the entry is unchanged.
    case unavailable
    /// The server refused it (`M_FORBIDDEN`), as a server with presence switched off refuses every presence request;
    /// the entry is unchanged.
    case refused
}

/// A caller of `awaitCallers` waiting.
private struct PresenceCallerWaiter {
    /// The user whose read it watches.
    let user: UserId
    /// The number of callers it waits for.
    let count: Int
    /// Ends its tracked wait (backbone 3.7), so a test parked here is idle to a manual clock.
    let resumer: TrackedResumer<Void, Never>
}
