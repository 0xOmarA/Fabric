internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// The sharing steps `prepareShares` and the share completion have in common (EI 1.17, 1.18): which shares
/// still need an Olm session, the claims for them, the move of devices that got none to `m.no_olm`, the notices
/// to deferred recipients, the send's dependencies and its policy outcome, and the completion intent that shares
/// late keys once claims or queries made progress.
///
/// ```swift
/// let sharing = SessionSharing(context: context, creator: creator)
/// let missing = try sharing.claimNeeds(rows, plan: plan, in: txn)
/// let dependencies = try sharing.dependencies(of: session, in: txn)
/// ```
struct SessionSharing {
    /// The facts, policy, clocks and wait registry.
    let context: EncryptionContext
    /// Creates the intents.
    let creator: IntentCreator

    /// The share context of `session` in `room`.
    func shareContext(of session: StoredOutboundSession, room: RoomId) throws(StoreFailure) -> ShareContext {
        ShareContext(room: room, session: try SessionText.of(session.sessionId), nextIndex: session.state.nextIndex.value)
    }

    /// The devices whose shares wait for an Olm session: pending shares without one (`missing`), and `m.no_olm`
    /// shares without one that were not claimed in this process within the hour (`retrying`, EI 1.15).
    func claimNeeds(_ rows: [KeyShareRow], plan: SharePlan, in txn: borrowing WriteTransaction) throws(StoreFailure) -> ClaimNeeds {
        let missing = try ShareDistribution.withoutSession(rows, plan: plan, in: txn)
        var retrying: [PlannedDevice] = []
        for row in rows {
            guard case .withheldRetrying = row.progress, let planned = plan.device(row.device, of: row.user),
                case .share = planned.verdict, !context.waits.recentlyClaimed(planned.address)
            else {
                continue
            }
            if try OlmSessionStore.sessions(with: planned.device.curve25519, in: txn).isEmpty {
                retrying.append(planned)
            }
        }
        return ClaimNeeds(missing: missing, retrying: retrying)
    }

    /// Queues claims for `devices` (none for none) and notes them in the registry.
    func claim(_ devices: [PlannedDevice], in txn: inout WriteTransaction) throws(StoreFailure) -> [IntentID] {
        guard !devices.isEmpty else {
            return []
        }
        let claims = try OlmChannels(creator: creator).claim(devices.map(\.recipient), in: &txn)
        context.waits.recordClaims(devices: devices.map(\.address))
        return claims
    }

    /// Moves the pending shares of `devices`, which got no Olm session within the bound, to `m.no_olm`: a notice
    /// goes out with the next distribution and the key follows once a session exists (EI 1.17).
    func deferToSession(_ devices: [PlannedDevice], context share: ShareContext, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard !devices.isEmpty else {
            return
        }
        let rows = try KeyShareStore.rows(of: share.session, in: txn)
        for device in devices {
            guard let row = rows.first(where: { $0.user == device.user.nid && $0.device == device.device.id }), row.progress == .pending else {
                continue
            }
            try KeyShareStore.update(row.with(.withheldRetrying(notice: .notQueued)), session: share.session, room: share.room, in: &txn)
        }
        Log.crypto.notice("\(devices.count, privacy: .public) devices without an Olm session get m.no_olm; their key follows later")
    }

    /// Sends the `m.no_olm` notices to `users`, new deferred recipients of `share`'s session, and remembers them
    /// as dependencies of the session's sends.
    func noticeDeferred(_ users: [UserNamed], context share: ShareContext, ownCurve: Curve25519PublicKey, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let notices = try ShareDistribution(creator: creator).queueDeferredNotices(
            users, session: share.session, room: share.room, ownCurve: ownCurve, in: &txn)
        context.waits.recordDeferredNotices(notices, session: share.session)
    }

    /// The live claim intents among `claims`.
    func live(_ claims: [IntentID], in txn: borrowing WriteTransaction) throws(StoreFailure) -> [IntentID] {
        var live: [IntentID] = []
        for claim in claims where try Self.isLive(claim, in: txn) {
            live.append(claim)
        }
        return live
    }

    /// The claims among `claims` a send waits for: the live ones, but for a claim paused after an answer that opened no
    /// channel, which asks again at its own pace (`ClaimKeysKind.pause(afterRound:)`, the audit's B-3) and which no send
    /// waits behind: the send has had the claim's answer.
    func awaited(_ claims: [IntentID], in txn: borrowing WriteTransaction) throws(StoreFailure) -> [IntentID] {
        var awaited: [IntentID] = []
        for claim in claims where try Self.isLive(claim, in: txn) {
            if case .found(let payload) = try IntentRecords.payload(of: claim, as: ClaimKeysKind.self, in: txn), payload.round > 0 {
                continue
            }
            awaited.append(claim)
        }
        return awaited
    }

    /// The to-device intents a send with `session` must wait for (`mustSucceedFirst`, C39): every live intent
    /// carrying a share or a withheld notice for a recipient of the session.
    func dependencies(of session: FabricCore.MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [IntentID] {
        var batches: [IntentID] = []
        for row in try KeyShareStore.rows(of: session, in: txn) {
            switch row.progress {
            case .encrypted(let batch), .withheld(_, .queued(let batch)), .withheldRetrying(.queued(let batch)):
                if try Self.isLive(batch, in: txn), !batches.contains(batch) {
                    batches.append(batch)
                }
            case .pending, .sent, .withheld(_, .notQueued), .withheldRetrying(.notQueued):
                break
            }
        }
        let notices = context.waits.deferredNotices(of: session)
        let liveNotices = try live(notices, in: txn)
        context.waits.retainDeferredNotices(liveNotices, session: session)
        return batches + liveNotices.filter { !batches.contains($0) }
    }

    /// The policy outcome of `session`: every device its key is withheld from, and every deferred recipient.
    func outcome(of session: FabricCore.MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> PolicyOutcome {
        var withheld: [WithheldDevice] = []
        for row in try KeyShareStore.rows(of: session, in: txn) {
            let code: WithheldCode
            switch row.progress {
            case .withheld(let withheldCode, _): code = withheldCode
            case .withheldRetrying: code = .noOlm
            case .pending, .encrypted, .sent: continue
            }
            guard case .interned(let user) = try txn.identifier(of: row.user) else {
                continue
            }
            withheld.append(WithheldDevice(user: user, target: .device(row.device), code: code))
        }
        for recipient in try DeferredRecipientStore.recipients(of: session, in: txn) {
            guard case .interned(let user) = try txn.identifier(of: recipient.user) else {
                continue
            }
            withheld.append(WithheldDevice(user: user, target: .allDevices, code: .noOlm))
        }
        return withheld.isEmpty ? .allDevices : .withheldFrom(withheld)
    }

    /// The live device-list query loop, created when none is live, for a completion to follow.
    func queryLoop(in txn: inout WriteTransaction) throws(StoreFailure) -> IntentID {
        try DeviceTracker(creator: creator).queryLoop(in: &txn)
    }

    /// Queues a share completion of `session` that runs once each of `after` completed an attempt (none for
    /// none): the claims and queries it follows make the late shares possible (EI 1.17).
    func scheduleCompletion(
        room: RoomId, session: FabricCore.MegolmSessionId, purpose: SendPurpose, after: [IntentID], in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard !after.isEmpty else {
            return
        }
        let natural = ([session.rawValue] + after.map(\.description).sorted()).joined(separator: "|")
        _ = try creator.insert(
            NewIntent<CompleteSharesKind>(
                id: IntentID.random(), payload: CompleteSharesPayload(room: room, session: session, purpose: purpose),
                key: IdempotencyKey(kind: CompleteSharesKind.id, naturalText: natural), source: .internalWork,
                dependencies: after.map { IntentDependency(target: $0, kind: .mustAttemptFirst) }, trace: TraceID.random()),
            in: &txn)
    }

    /// Whether an intent may still run: it exists and is pending, awaiting observation or parked.
    static func isLive(_ id: IntentID, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .found(let header) = try IntentRecords.header(of: id, in: txn) else {
            return false
        }
        switch header.state {
        case .pending, .awaitingObservation, .parked: return true
        case .succeeded, .failed, .cancelled: return false
        }
    }
}

/// The devices whose shares wait for an Olm session.
struct ClaimNeeds: Sendable {
    /// Pending shares without a session: the send waits for them, bounded.
    let missing: [PlannedDevice]
    /// `m.no_olm` shares without a session, due for another claim: nothing waits for them.
    let retrying: [PlannedDevice]
}
