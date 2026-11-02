package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
internal import FabricWork

/// The `fetchState` and `applyState` steps that `sync.repairRoom` and `sync.refreshRoomState` share (DC 6.9,
/// 9.1).
///
/// `fetchState` is one idempotent read, `GET /rooms/{roomId}/state`, issued at a known commit (the stream-wins rule
/// keeps keys the stream wrote after it), whose events are written to the intent's spill file. Each `applyState` is one
/// transaction: it checks the room's `room_epoch` and that no `state_after` lagging its timeline was applied after the
/// fetch (`predatesRefreshWait`; stale work restarts at `capture`), then reads the next records from
/// the spill file in small batches and upserts each batch through the state writer's snapshot path, until the chunk
/// holds 2,000 events or 2 MiB (`SnapshotChunkLimits`, counts only, so chunk boundaries are the same in every run,
/// CR-W13-37); the last chunk also deletes the
/// non-member keys the snapshot did not write and sets both coverages complete. A missing spill file (always after an
/// ownership change, whose acquisition empties `staging/spill/`) is `missing`: the caller fetches the snapshot again,
/// so nothing reads a file another process wrote. A 20,000-member room is at least ten transactions, never one (attack
/// R1-P6).
///
/// ```swift
/// let steps = StateSnapshotSteps(sender: coordinator, account: key, readers: readers, paths: store.paths, ingest: ingest)
/// let fetched = try await steps.fetch(room, intent: id, trace: trace)          // in runRemote
/// let result = try steps.applyChunk(room, intent: id, capture: capture, application: app, in: &txn)   // in runLocal
/// ```
package struct StateSnapshotSteps: Sendable {
    /// The coordinator.
    private let sender: any RequestSender
    /// The account the reads are sent for.
    private let scope: RequestScope
    /// The store's readers, for the commit a fetch is issued at.
    private let readers: ReaderPool
    /// The account's files, for the spill file.
    private let paths: AccountPaths
    /// The state writer's snapshot path.
    private let ingest: RoomStateIngest
    /// The bounds of one chunk.
    private let limits: SnapshotChunkLimits

    /// Steps of `account`'s store at `paths`, reading through `sender`.
    package init(sender: any RequestSender, account: AccountKey, readers: ReaderPool, paths: AccountPaths, ingest: RoomStateIngest) {
        self.init(sender: sender, account: account, readers: readers, paths: paths, ingest: ingest, limits: .standard)
    }

    /// Steps with explicit chunk bounds (production keeps `standard`; a test lowers them to see several chunks in a
    /// small room).
    package init(
        sender: any RequestSender, account: AccountKey, readers: ReaderPool, paths: AccountPaths, ingest: RoomStateIngest,
        limits: SnapshotChunkLimits
    ) {
        self.sender = sender
        scope = .account(account)
        self.readers = readers
        self.paths = paths
        self.ingest = ingest
        self.limits = limits
    }

    /// `fetchState`: reads the store's commit, `GET /rooms/{roomId}/state`, and writes the events to the
    /// intent's spill file. A definitive rejection (the user may no longer see the room's state) is returned,
    /// not thrown, so the calling kind can record it in the room's health.
    func fetch(_ room: RoomId, intent: IntentID, trace: TraceID) async throws(RemoteFailure) -> SnapshotFetch {
        let issuedAt: CommitSeq
        do {
            issuedAt = try await readers.read { _ throws(StoreFailure) in () }.version.commitSeq
        } catch {
            throw .classified(error.failureClass(under: .salvageReadOnly))
        }
        let received: Received<[ReceivedEvent]>
        do {
            received = try await sender.read(
                GetRoomState(roomId: room), scope: scope, options: ReadOptions(base: SendOptions(priority: .maintenance, trace: trace)))
        } catch .rejected(let kind, _) {
            guard let code = kind.errorCode ?? MatrixErrorKind.unknown.errorCode else {
                throw .classified(.permanent)
            }
            return .rejected(code)
        } catch {
            throw RemoteFailure(error)
        }
        do {
            _ = try StateSnapshotSpill(paths: paths, intent: intent).write(received.value.map(\.event.raw.bytes))
        } catch {
            throw .classified(error.failureClass)
        }
        return .spilled(SnapshotApplication(issuedAt: issuedAt))
    }

    /// `applyState`: applies the next chunk of the spilled snapshot, finishing the snapshot with its last chunk.
    ///
    /// The chunk is read and written one small batch at a time until a bound of `limits` is reached (the reader then
    /// hands out an empty batch), the first batch always, so every transaction makes progress. A spill file that turns out malformed after some batches were
    /// written ends the chunk there; the next transaction then finds it at its first batch and reports `missing`
    /// without writing anything.
    func applyChunk(
        _ room: RoomId, intent: IntentID, capture: SnapshotCapture, application: SnapshotApplication, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> SnapshotChunkResult {
        guard try Self.isCurrent(room, capture: capture, in: txn), try !Self.predatesRefreshWait(room, issuedAt: application.issuedAt, in: txn) else {
            return .stale
        }
        let reader: SpillReader
        let first: [SpillRecord]
        do {
            switch try StateSnapshotSpill(paths: paths, intent: intent).open(from: application.cursor, limits: limits) {
            case .missing: return .missing
            case .opened(let opened): reader = opened
            }
            first = try reader.nextBatch()
        } catch {
            return try Self.unreadable(error)
        }
        var applied = try apply(first, to: application, room: room, in: &txn)
        while true {
            let batch: [SpillRecord]
            do {
                batch = try reader.nextBatch()
            } catch {
                switch error {
                case .malformed: return .applied(applied.application)
                case .diskFull, .io: return try Self.unreadable(error)
                }
            }
            guard !batch.isEmpty else {
                break
            }
            applied = try apply(batch, to: applied.application, room: room, in: &txn)
        }
        switch reader.position {
        case .more:
            return .applied(applied.application)
        case .last:
            return .finished(try ingest.finishSnapshot(room: room, firstChunkCommit: applied.firstChunk, issuedAt: applied.issuedAt, in: &txn))
        }
    }

    /// Writes one batch of records through the state writer's snapshot path; a record that is not an event is skipped
    /// (it has no key to write).
    private func apply(_ records: [SpillRecord], to application: SnapshotApplication, room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StartedApplication
    {
        let events = records.compactMap { record -> Decoded<TimelineEvent>? in
            guard let document = try? JSONDocument.parse(record.bytes) else {
                return nil
            }
            return TimelineEvent.decode(document.root, room: .container(room))
        }
        let outcome = try ingest.applySnapshotChunk(events, room: room, issuedAt: application.issuedAt, position: application.nextChunk, in: &txn)
        return application.applied(through: records.last?.end ?? application.cursor, committing: outcome.commit)
    }

    /// What a spill failure means: a malformed file is `missing` (the snapshot is fetched again), and a full disk or
    /// another file-system fault fails the transaction, rolling back its writes, for the engine's retry.
    private static func unreadable(_ failure: SpillFailure) throws(StoreFailure) -> SnapshotChunkResult {
        switch failure {
        case .malformed: return .missing
        case .diskFull: throw .diskFull
        case .io(let code): throw .io(code: Int32(truncatingIfNeeded: code))
        }
    }

    /// Deletes the intent's spill file, once the snapshot's last chunk has committed.
    func discardSpill(of intent: IntentID) {
        StateSnapshotSpill(paths: paths, intent: intent).delete()
    }

    /// Whether the room's `room_epoch` is still the captured one (backbone 6.3).
    static func isCurrent(_ room: RoomId, capture: SnapshotCapture, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return false
        }
        return meta.roomEpoch == capture.roomEpoch
    }

    /// Whether a snapshot fetched at `issuedAt` predates the stream delta that left the room awaiting a refresh (its
    /// `state_after` lagged its own timeline for a key that decides who gets the room's keys, DC 6.10): its answer may be
    /// the state that delta lagged behind, so it neither ends the wait nor completes the member list, and the snapshot is
    /// fetched again.
    static func predatesRefreshWait(_ room: RoomId, issuedAt: CommitSeq, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return false
        }
        return meta.stateCoverage.awaitsRefresh(after: issuedAt)
    }

    /// Whether the room's encryption waits for a state refresh (`RoomStateCoverage.awaitsRefresh`, DC 6.10). Read by a
    /// refresh after its snapshot finished: the finish wrote `full`, so a wait the room shows then comes from a delta
    /// committed after the snapshot's last chunk, which the snapshot cannot answer.
    static func awaitsRefresh(_ room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return false
        }
        return meta.stateCoverage.awaitsRefresh
    }

    /// Records the room's current `room_epoch` without moving it, for a state refresh: a refresh is not a
    /// structural reset, so it must never make a running repair's chunks stale (each restarting the other
    /// would never end); `nil` for a room the store has never applied.
    static func observe(_ room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) -> SnapshotCapture? {
        guard case .known(let meta) = try RoomMetaStore.presence(of: try txn.intern(room), in: txn) else {
            return nil
        }
        return SnapshotCapture(roomEpoch: meta.roomEpoch, commit: try PendingCommit.read(in: txn))
    }

    /// Captures the room for a repair: bumps its `room_epoch` (a structural reset that makes any
    /// pagination or earlier snapshot of the room stale, backbone 6.3) and records it with the commit; `nil`
    /// for a room the store has never applied.
    static func capture(_ room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) -> SnapshotCapture? {
        let nid = try txn.intern(room)
        guard case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return nil
        }
        let next: RoomEpoch
        do {
            next = try meta.roomEpoch.next()
        } catch {
            throw TimelineSlots.invariant("room_epoch exhausted")
        }
        try RoomMetaStore.updateMembership(
            meta.ownMembership, membershipEpoch: meta.membershipEpoch, roomEpoch: next, room: room, nid: nid, in: &txn)
        return SnapshotCapture(roomEpoch: next, commit: try PendingCommit.read(in: txn))
    }
}

/// What `fetchState` got.
enum SnapshotFetch: Sendable, Equatable {
    /// The snapshot is in the spill file, issued at this commit.
    case spilled(SnapshotApplication)
    /// The server refused the read definitively.
    case rejected(ErrorCode)
}

/// What one `applyState` transaction did.
enum SnapshotChunkResult: Sendable, Equatable {
    /// The room's `room_epoch` moved on, or the snapshot predates a `state_after` that lagged its timeline: nothing was
    /// written, and the work restarts at `capture`.
    case stale
    /// The spill file is gone: nothing was written, and the snapshot is fetched again.
    case missing
    /// A chunk was applied; more remain.
    case applied(SnapshotApplication)
    /// The last chunk was applied and the snapshot finished.
    case finished(EncryptionTrail)
}
