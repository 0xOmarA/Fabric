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
        ShareContext(
            room: room, session: try SessionText.of(session.sessionId), nextIndex: session.state.nextIndex.value,
            reachesBack: ShareContext.reaches(createdAt: session.createdAt, now: context.homeserverClock.now()))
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

    /// Logs what a send's shares came to, once they are ready: how many devices get the key and how many do not, by
    /// reason, with no user or device named.
    func logTally(of share: ShareContext, in txn: borrowing WriteTransaction) throws(StoreFailure) {
        let records = try WithheldShareRecord.devices(of: share.session, in: txn)
        let index = MessageIndex(share.nextIndex)
        let tally = SendShareTally(rows: try KeyShareStore.rows(of: share.session, in: txn), records: records, index: index)
        Log.crypto.info("a send's key shares: \(tally.line, privacy: .public)")
        // Each device left out, named, so the account's own exported log tells why a person could not read a message (the
        // owner's report 9 of 2026-11-22); user and device IDs only, never content.
        for record in records where record.counts(against: index) {
            guard case .interned(let user) = try txn.identifier(of: record.user) else {
                continue
            }
            let device = if case .device(let id) = record.target { LoggedIdentifier.device(id.rawValue) } else { "every device" }
            Log.crypto.notice(
                "device \(device, privacy: .public) of \(user.rawValue, privacy: .public) got no key for this message: \(record.reason.logName, privacy: .public)"
            )
        }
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
            guard case .interned(let user) = try txn.identifier(of: recipient.user), user != context.device.user else {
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

/// One send's shares, counted: the devices that get the key, and those that do not by reason (a user whose devices had
/// not arrived counts once), for the message the send uses.
///
/// ```swift
/// SendShareTally(rows: rows, records: records, index: MessageIndex(4)).line   // "12 devices get the key; 3 do not: 2 unverified device, 1 no encrypted channel"
/// ```
struct SendShareTally {
    /// The devices whose share is pending, encrypted or sent.
    let shared: Int
    /// The refused, by reason, in `KeyRefusalReason` order, with no zero.
    let refused: [(reason: KeyRefusalReason, count: Int)]

    /// The tally of a session's share `rows` and withheld `records`, for the message at `index`.
    init(rows: [KeyShareRow], records: [WithheldShare], index: MessageIndex) {
        shared = rows.count { row in
            switch row.progress {
            case .pending, .encrypted, .sent: true
            case .withheld, .withheldRetrying: false
            }
        }
        let counted = records.filter { $0.counts(against: index) }
        refused = KeyRefusalReason.allCases.compactMap { reason in
            let count = counted.count { $0.reason == reason }
            return count > 0 ? (reason, count) : nil
        }
    }

    /// The log line.
    var line: String {
        let total = refused.reduce(0) { $0 + $1.count }
        guard total > 0 else {
            return "\(shared) devices get the key; none refused"
        }
        return "\(shared) devices get the key; \(total) do not: " + refused.map { "\($0.count) \($0.reason.logName)" }.joined(separator: ", ")
    }
}

extension KeyRefusalReason {
    /// The reason's words in a log line.
    var logName: String {
        switch self {
        case .recordedBeforeReasons: "refused before reasons were kept"
        case .deviceNotVerified: "unverified device"
        case .ownerHasNoIdentity: "owner without verification"
        case .ownerNotVerified: "owner not verified"
        case .noChannelYet: "no encrypted channel"
        case .deviceListPending: "devices still arriving"
        case .serverUnreachable: "server not answering"
        case .listedWrongly: "its keys don't check out"
        }
    }
}
