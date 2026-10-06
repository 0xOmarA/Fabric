package import FabricCore
package import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// Applies one unit of a sync response inside its fenced transaction (backbone 2.2, 2.7; DC 6.4 "Commit order per
/// segment"). The transaction body is synchronous: everything a unit needs comes in with it.
///
/// Order per unit: (1) the position check (the stored token must still be the request's `since`, so the position
/// is never ahead of an effect, Law 1); (2, 3) head units: to-device events strictly in server order, then key
/// metadata; (4) global account data, push rules first; (5) rooms, each inside `txn.isolated(.room(id))` with its
/// projections (`RoomIngest`); a room whose savepoint throws an isolatable failure is quarantined behind a gap and
/// its residue kept (DC 6.9), and every other room still commits; (5a) a state part of an oversized room as its own
/// unit; (7) the final unit writes the new position and, for a new store's skeleton, `initialized`. The writer then
/// runs the cross-room projections over the unit's dirty set and commits.
///
/// A bootstrap chunk takes the same path without the position: its units mark the chunk's rooms done (DC 6.5).
///
/// ```swift
/// let outcome = try await writer.write(.syncBatch(trace, kind, unit.batchSegment, position: digest), context: context) { txn in
///     try applier.apply(unit, delivery: .stream(response), ledger: ledger, prepared: prepared, in: &txn)
/// }.value
/// ```
package struct BatchApplier: Sendable {
    /// The account.
    private let account: UserId
    /// EI's ingest.
    private let crypto: CryptoIngest
    /// The quarantine write.
    private let quarantine: QuarantineWrite
    /// One room's application.
    private let rooms: RoomIngest

    /// An applier for `account`'s store, whose intents (repairs, refreshes, sender lookups, EI's queries) are created
    /// through `kinds`.
    package init(account: UserId, crypto: CryptoIngest, kinds: IntentKindRegistry) {
        self.account = account
        self.crypto = crypto
        let anomalies = RoomAnomalies(kinds: kinds)
        quarantine = QuarantineWrite(account: account, anomalies: anomalies)
        rooms = RoomIngest(
            account: account, crypto: crypto, anomalies: anomalies, creator: IntentCreator(kinds: kinds),
            settlement: SyncRoomSettlement(account: account, cascade: RedactionCascade(eraser: DecryptionPayloadEraser(decryption: crypto.decryption))))
    }

    /// Applies `unit` of a response delivered as `delivery`, given what earlier units recorded in `ledger`.
    package func apply(
        _ unit: SyncUnit, delivery: ApplyDelivery, ledger: ResponseLedger, prepared: PreparedRooms, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> UnitOutcome {
        if case .stream(let response) = delivery {
            try StreamPositionStore.check(response.planned, in: txn)
        }
        var ledger = ledger
        var quarantined: [RoomId] = []
        var toDevice: ToDeviceSummary?
        switch unit.content {
        case .head(let head):
            toDevice = try applyHead(head, delivery: delivery, in: &txn)
        case .rooms(let head, let units):
            if let head {
                toDevice = try applyHead(head, delivery: delivery, in: &txn)
            }
            for room in units {
                if try applyRoom(room, delivery: delivery, ledger: &ledger, prepared: prepared, in: &txn) {
                    quarantined.append(room.room)
                }
            }
        case .statePart(let part):
            try applyPart(part, delivery: delivery, ledger: &ledger, in: &txn)
        }
        if case .fail = SyncCrashPoints.beforeCommit.reach() {
            throw SyncCrashPoints.injected(SyncCrashPoints.beforeCommit)
        }
        if case .final = unit.finality, case .stream(let response) = delivery {
            try finish(response, in: &txn)
        }
        return UnitOutcome(ledger: ledger, quarantined: quarantined, toDevice: toDevice)
    }

    /// Head sections: applied for the stream only; a bootstrap chunk's head acknowledges and applies nothing (D1).
    private func applyHead(_ head: HeadUnit, delivery: ApplyDelivery, in txn: inout WriteTransaction) throws(StoreFailure) -> ToDeviceSummary? {
        guard case .stream(let response) = delivery else {
            return nil
        }
        let context = response.ingestContext(toDeviceCount: head.responseToDeviceCount)
        let summary = try crypto.applyToDevice(head.segment.toDevice, context: context, in: &txn)
        if case .complete = head.portion {
            try crypto.applyKeyMetadata(head.segment.keyMetadata, context: context, in: &txn)
            try GlobalAccountData.write(head.segment.accountData, in: &txn)
        }
        return summary
    }

    /// One room of a room unit; returns whether it was quarantined.
    private func applyRoom(
        _ room: UnitRoom, delivery: ApplyDelivery, ledger: inout ResponseLedger, prepared: PreparedRooms, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> Bool {
        defer { ledger.finishedRooms.append(room.room) }
        switch room {
        case .malformed(let malformed):
            let failure = StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "malformed room section: \(malformed.error.failure)"))
            return try isolate(failure, delta: malformed.emptyDelta, raw: malformed.raw.bytes, delivery: delivery, in: &txn)
        case .delta(let unit):
            if let failure = ledger.failedRooms[unit.delta.room] {
                return try isolate(failure, delta: unit.delta, raw: unit.raw.bytes, delivery: delivery, in: &txn)
            }
            let current = ledger
            do {
                let outcome = try txn.isolated(.room(unit.delta.room)) { txn throws(StoreFailure) in
                    try rooms.apply(unit, delivery: delivery, prepared: prepared.decryptions(of: unit.delta.room), ledger: current, in: &txn)
                }
                if outcome.planned {
                    ledger.plannedRooms += 1
                }
                return false
            } catch {
                guard case .isolatable = error.scope else {
                    throw error
                }
                return try isolate(error, delta: unit.delta, raw: unit.raw.bytes, delivery: delivery, in: &txn)
            }
        }
    }

    /// One state part; a failure is remembered so the room's later parts are skipped and its final part quarantined.
    private func applyPart(_ part: StatePartUnit, delivery: ApplyDelivery, ledger: inout ResponseLedger, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let room = part.part.room
        guard ledger.failedRooms[room] == nil else {
            return
        }
        do {
            let before = try txn.isolated(.room(room)) { txn throws(StoreFailure) in try rooms.apply(part, delivery: delivery, in: &txn) }
            if let before {
                ledger.coverageBeforeParts[room] = before
            }
        } catch {
            guard case .isolatable = error.scope else {
                throw error
            }
            Log.sync.error("state part \(part.part.index, privacy: .public) of a room failed: \(error.caseName, privacy: .public)")
            ledger.failedRooms[room] = error
        }
    }

    /// Quarantines a stream room (DC 6.9); a bootstrap chunk's room returns to pending instead (the stream is not
    /// involved, nothing it delivered is lost). Returns whether the room was quarantined.
    private func isolate(_ failure: StoreFailure, delta: RoomDelta, raw: [UInt8], delivery: ApplyDelivery, in txn: inout WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        switch delivery {
        case .stream(let response):
            Log.sync.error("room quarantined: \(failure.caseName, privacy: .public)")
            let sealed = try QuarantineSealing.raw(raw, room: delta.room, in: txn)
            let edges = QuarantineStreamEdges(since: response.planned.since, nextBatch: response.nextBatch, epoch: response.planned.epoch.value)
            _ = try quarantine.write(
                QuarantinedDelta(delta: delta, failure: failure, raw: sealed, stream: edges, batch: response.kind), trace: response.trace, in: &txn)
            return true
        case .bootstrap:
            Log.sync.error("bootstrap chunk room failed: \(failure.caseName, privacy: .public)")
            try BootstrapPlanStore.markFailed(delta.room, in: &txn)
            return false
        }
    }

    /// The final unit's writes: the new position, and `initialized` for a new store's skeleton (DC 22, row 22.5).
    private func finish(_ response: StreamResponse, in txn: inout WriteTransaction) throws(StoreFailure) {
        try StreamPositionStore.advance(response.planned, to: response.nextBatch, filterDigest: response.filterDigest, in: &txn)
        if case .skeleton = response.kind, try txn.storeMeta().lifecycle != .initialized {
            try txn.setLifecycle(.initialized)
        }
    }
}

/// The prepare stage's pre-decryptions of a unit's rooms (backbone 2.1 `PreparedSegment`).
package struct PreparedRooms: Sendable {
    /// The results by room.
    private let rooms: [RoomId: PreparedDecryptions]

    /// Nothing prepared: every event decrypts inside the transaction.
    package static let none = PreparedRooms(rooms: [:])

    /// Results from their parts.
    package init(rooms: [RoomId: PreparedDecryptions]) {
        self.rooms = rooms
    }

    /// The results of `room`.
    func decryptions(of room: RoomId) -> PreparedDecryptions {
        rooms[room] ?? .none
    }
}

/// The bytes a quarantine row keeps: sealed for an encrypted room (DC 6.9, 2.4).
enum QuarantineSealing {
    /// `raw` as plain or sealed bytes by the room's encryption.
    static func raw(_ raw: [UInt8], room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> QuarantineRaw {
        guard case .interned(let nid) = try txn.lookup(room), case .encrypted = try RoomEncryptionStore.encryption(of: nid, in: txn) else {
            return .plain(raw)
        }
        return .sealed(raw)
    }
}

/// An empty delta of a malformed room, for the quarantine's residue (nothing to apply but the seal and gap).
extension MalformedRoom {
    /// The delta.
    var emptyDelta: RoomDelta {
        let section: MembershipSection =
            switch group {
            case .join: .join
            case .leave: .leave
            case .invite: .invite(StrippedRoomState(events: []))
            case .knock: .knock(StrippedRoomState(events: []))
            }
        return RoomDelta(
            room: room, section: section, state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .limited, prevBatch: nil, requestedLimit: limit), receipts: [], accountData: [],
            hints: .none)
    }
}
