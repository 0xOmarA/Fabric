package import FabricCore
package import FabricStore
internal import FabricWork
internal import os

/// `prepareShares` (EI 1.17, 1.18, 1.35): the prerequisites, the bounded waits for device lists and Olm sessions,
/// the room's session (rotated here and only here), the share rows, and the to-device intents the send depends
/// on.
///
/// Called again until it returns `ready`, `blocked`, `notEncrypted` or `failed`; each call is idempotent over the rows it
/// finds, so a re-run after a restart continues where the last committed call left off.
extension EncryptionService {
    /// Ensures a valid outbound session (rotating it here, and only here, when a trigger of EI 1.19 holds or the
    /// row is marked retiring) and creates the key-share work; returns what the send must wait for.
    package func prepareShares(room: RoomId, purpose: SendPurpose, send: IntentID, in txn: inout WriteTransaction)
        throws(StoreFailure) -> SharePreparation
    {
        let interval = Signposts.begin(.cryptoKeyShare)
        defer { interval.end() }
        let preparation = try prepare(room: room, purpose: purpose, send: send, in: &txn)
        if case .waiting = preparation {
            return preparation
        }
        context.waits.finish(send)
        return preparation
    }

    /// How long, in time online, `send` has waited for a room expected encrypted to show its whole creation (DC's
    /// `SendGate`): the clock starts at the first call and ends when the send's shares are prepared. It counts like the
    /// wait for the server's time, so a message into a room whose state never comes is marked not sent as late as one
    /// whose server never answers, never earlier and never in clear.
    package func serverWait(of send: IntentID) -> Duration {
        context.waits.onlineElapsed(.roomState, of: send, online: context.onlineTime())
    }

    /// How long, in time online, `send` has waited at `encrypt` for its key shares to settle; the first call starts the
    /// clock and `endSettlementWait(of:)` ends it (UNSTABLE-10: a share parked or never answered held the send for good).
    package func settlementWait(of send: IntentID) -> Duration {
        context.waits.onlineElapsed(.shareSettlement, of: send, online: context.onlineTime())
    }

    /// Ends `send`'s waits: its shares settled and it encrypts, or it gave up.
    package func endSettlementWait(of send: IntentID) {
        context.waits.finish(send)
    }

    /// The bound of `serverWait(of:)`: the wait for the server's time.
    package var serverWaitBound: Duration {
        context.bounds.serverTime
    }

    /// `preparation`, or its failure once a wait that cannot be gone around (the server's time, the identity gate) lasted
    /// its bound in time online: time without a network path does not count, as a plain send does not give up offline
    /// (`RetryProfile.roomSend`); the engine runs the step only on a path, so the wait is read again once one returns.
    private func bounded(_ preparation: SharePreparation, send: IntentID) -> SharePreparation {
        guard case .waiting(let wait, let recheck) = preparation else {
            return preparation
        }
        let phase: WaitPhase
        let bound: Duration
        let failure: ShareFailure
        switch wait {
        case .homeserverTimeUnknown: (phase, bound, failure) = (.serverTime, context.bounds.serverTime, .serverNotAnswering)
        case .gateUnconfirmed: (phase, bound, failure) = (.identityGate, context.bounds.identityGate, .identityUnconfirmed)
        case .ownMembershipPending, .membersIncomplete, .deviceListsQuerying, .olmSessionsClaiming: return preparation
        }
        let waited = context.waits.onlineElapsed(phase, of: send, online: context.onlineTime())
        guard waited < bound else {
            Log.crypto.notice("a send's key shares gave up after the bound: \(failure.name, privacy: .public)")
            return .failed(failure)
        }
        let next = bound - waited
        switch recheck {
        case .onStoreChange: return .waiting(wait, recheck: .onStoreChangeOrAfter(next))
        case .onStoreChangeOrAfter(let after): return .waiting(wait, recheck: .onStoreChangeOrAfter(min(after, next)))
        }
    }

    /// One preparation pass.
    private func prepare(room: RoomId, purpose: SendPurpose, send: IntentID, in txn: inout WriteTransaction)
        throws(StoreFailure) -> SharePreparation
    {
        let inputs: ShareInputs
        switch try SharePrerequisites(context: context).check(room: room, purpose: purpose, in: &txn) {
        case .unmet(let preparation): return bounded(preparation, send: send)
        case .met(let met): inputs = met
        }
        let lists = try DeviceListReadiness(tracker: DeviceTracker(creator: creator)).check(inputs.users, now: inputs.now, failing: .askAgain, in: &txn)
        if !lists.pending.isEmpty {
            let waited = context.waits.elapsed(.deviceLists, of: send)
            guard waited >= context.bounds.deviceLists else {
                return .waiting(
                    .deviceListsQuerying(lists.pending.map(\.id)), recheck: .onStoreChangeOrAfter(context.bounds.deviceLists - waited))
            }
            Log.crypto.notice("device lists of \(lists.pending.count, privacy: .public) recipients still pending after the bound")
        }
        let plan = try SharePlanner(own: context.device).plan(
            inputs.users, purpose: purpose, policy: inputs.policy, unsettled: lists.unsettled, in: txn)
        let ensured = try OutboundLifecycle(own: inputs.own).ensure(
            room: room, settings: inputs.settings, history: inputs.history, recipients: SessionRecipientsCheck(plan: plan, purpose: purpose),
            aging: inputs.aging, in: &txn)
        let sharing = SessionSharing(context: context, creator: creator)
        let share = try sharing.shareContext(of: ensured.session, room: room)
        let newDeferred = try ShareReconciler.reconcile(
            share, plan: plan, rows: try KeyShareStore.rows(of: share.session, in: txn),
            deferred: try DeferredRecipientStore.recipients(of: share.session, in: txn), in: &txn)
        let knownUsers = Set(plan.devices.map { $0.user.nid })
        let unlisted = newDeferred.filter { !knownUsers.contains($0.nid) && $0.id != context.device.user }
        try sharing.noticeDeferred(unlisted, context: share, ownCurve: inputs.own.curve25519, in: &txn)
        if !newDeferred.isEmpty {
            try sharing.scheduleCompletion(
                room: room, session: share.session, purpose: purpose, after: [try sharing.queryLoop(in: &txn)], in: &txn)
        }
        switch try claimPhase(send: send, share: share, plan: plan, sharing: sharing, in: &txn) {
        case .wait(let devices, let remaining):
            return .waiting(.olmSessionsClaiming(devices), recheck: .onStoreChangeOrAfter(remaining))
        case .proceed(let liveClaims):
            try sharing.scheduleCompletion(room: room, session: share.session, purpose: purpose, after: liveClaims, in: &txn)
        }
        try ShareDistribution(creator: creator).distribute(
            ensured.session, room: room, plan: plan, ownCurve: inputs.own.curve25519, in: &txn)
        // The devices their server listed wrongly get no key under any choice; the message names them (EI 1.14).
        try WithheldShareRecord.listedWrongly(
            inputs.users.map(\.nid), session: share.session, fromIndex: share.nextIndex, in: &txn)
        try sharing.logTally(of: share, in: txn)
        if try TrustGraph.deviceTrust(of: context.device.user, device: context.device.device, own: context.device, in: txn) == .notCrossSigned {
            // The account's own log says it at each send: people whose clients hide messages from unverified devices
            // (`end_to_end_encryption.md` lines 68 to 71) won't see this one (the owner's report 9 of 2026-11-22).
            Log.crypto.notice("this Mac is not verified: people whose apps hide messages from unverified devices won't see this message")
        }
        return .ready(
            session: OutboundSessionRef(sessionId: share.session), dependencies: try sharing.dependencies(of: share.session, in: txn),
            outcome: try sharing.outcome(of: share.session, in: txn))
    }

    /// The bounded wait for Olm sessions: the send's claims are issued once, the send waits while one is live and
    /// has not had its answer (`SessionSharing.awaited`) and the bound has not expired, and afterwards the devices
    /// still without a session move to `m.no_olm` (their key follows once a claim opens their channel). Devices due
    /// for another claim are claimed along, and never waited for.
    private func claimPhase(
        send: IntentID, share: ShareContext, plan: SharePlan, sharing: SessionSharing, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> ClaimPhase {
        let needs = try sharing.claimNeeds(try KeyShareStore.rows(of: share.session, in: txn), plan: plan, in: txn)
        let claims: [IntentID]
        switch context.waits.claims(of: send) {
        case .issued(let issued):
            let unclaimed = needs.missing.filter { !context.waits.recentlyClaimed($0.address) }
            claims = issued + (try sharing.claim(unclaimed, in: &txn))
            if !unclaimed.isEmpty {
                context.waits.noteClaims(claims, for: send)
            }
        case .notIssued:
            guard !(needs.missing.isEmpty && needs.retrying.isEmpty) else {
                return .proceed(liveClaims: [])
            }
            claims = try sharing.claim(needs.missing + needs.retrying, in: &txn)
            context.waits.noteClaims(claims, for: send)
        }
        let live = try sharing.live(claims, in: txn)
        guard !needs.missing.isEmpty else {
            return .proceed(liveClaims: live)
        }
        let waited = context.waits.elapsed(.olmSessions, of: send)
        if try !sharing.awaited(live, in: txn).isEmpty, waited < context.bounds.olmSessions {
            return .wait(needs.missing.map(\.address), remaining: context.bounds.olmSessions - waited)
        }
        try sharing.deferToSession(needs.missing, context: share, in: &txn)
        return .proceed(liveClaims: live)
    }
}

/// What the Olm-session phase of a preparation decided.
private enum ClaimPhase {
    /// Wait for these devices' sessions for at most this long.
    case wait([DeviceAddress], remaining: Duration)
    /// Go on; a completion follows these live claims.
    case proceed(liveClaims: [IntentID])
}
