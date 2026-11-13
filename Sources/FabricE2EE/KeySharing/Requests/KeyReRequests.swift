package import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// Asking the account's own devices again for the keys of history this Mac still cannot read (EI 1.22), at the two
/// moments their answer changes: this Mac becomes cross-signed (its other devices answer only a verified device, so the
/// requests sent while it was unverified went unanswered and still stand as sent), and another own device cross-signed
/// by the current self-signing key appears (it was never asked). `followed(from:to:)` compares what one device-list
/// answer changed and, at either moment, clears the requests that were sent or cancelled for sessions still unreadable
/// and marks `KeyReRequestJob`, which opens one request per such session in bounded batches. A trusted backup needs
/// nothing here: the backup restore starts by itself once a key that opens it is held, verification's secret sharing
/// included (`BackupRestoreJob`).
///
/// ```swift
/// let before = try KeyReRequests.askable(of: own, in: txn)
/// // apply the device list answer
/// try KeyReRequests.followed(from: before, to: try KeyReRequests.askable(of: own, in: txn), in: &txn)
/// ```
package enum KeyReRequests {
    /// The single mark item of a pending pass.
    static let pass: [UInt8] = [1]

    /// Who could answer this device's key requests now.
    package struct Askable: Sendable, Equatable {
        /// Whether this device carries its owner's current self-signing signature.
        let thisDeviceSigned: Bool
        /// The other own devices cross-signed by the current self-signing key.
        let others: Set<DeviceId>
    }

    /// Who could answer `device`'s key requests in `txn`.
    package static func askable(of device: OwnDevice, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Askable {
        let others = Set(try OwnTrustedDevices.others(of: device, in: txn))
        guard case .interned(let user) = try txn.lookup(device.user), case .found(let own) = try DeviceStore.device(device.device, of: user, in: txn)
        else {
            return Askable(thisDeviceSigned: false, others: others)
        }
        return Askable(thisDeviceSigned: try DeviceCrossSigning.verdict(for: own, owner: device.user, in: txn) == .crossSigned, others: others)
    }

    /// Starts a pass when `after` can answer what `before` could not: this device newly signed, or a new trusted own
    /// device. Nothing happens when no other own device can answer at all.
    package static func followed(from before: Askable, to after: Askable, in txn: inout WriteTransaction) throws(StoreFailure) {
        let newlySigned = after.thisDeviceSigned && !before.thisDeviceSigned
        let newDevices = !after.others.subtracting(before.others).isEmpty
        guard !after.others.isEmpty, newlySigned || newDevices else {
            return
        }
        try schedule(in: &txn)
    }

    /// Clears the sent and cancelled requests of sessions still unreadable, so each is asked once more, and marks the
    /// pass.
    static func schedule(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(ReRequestStatement.clearAnswered, NoBindings(), effect: .bookkeeping)
        try JobMarks.add(job: KeyReRequestJob.name, item: pass, priority: MarkPriority(0), in: &txn)
        Log.crypto.info("key requests to be asked again: this device or the devices that can answer it changed")
    }
}

/// `e2ee.reRequestKeys` (EI 1.22): one pass of `KeyReRequests`, a request for every unreadable session that has none.
///
/// Each chunk opens requests only while fewer than `limits.inFlight` requests are still unsent, and at most that many:
/// every request's intent waits 10 s for the key to arrive by itself and then sends one to-device message to the own
/// devices that can answer, so at most `inFlight` such messages go out per wait, and a long history is asked for at a
/// pace the server and the answering devices take, never in one burst. The drain wakes at every commit, so the next
/// chunk follows as requests go out. A chunk that finds no session left, or nobody to ask, ends the pass. One line per
/// chunk, never per session.
///
/// ```swift
/// try jobs.register(KeyReRequestJob(device: own, creator: creator, policy: access.keyRequests))
/// ```
package struct KeyReRequestJob: DeferredJob {
    /// `e2ee.reRequestKeys`.
    package static let name = JobName("e2ee.reRequestKeys")
    /// The app or the agent, as key requests are.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Background maintenance.
    package static let priority = JobPriority.normal
    /// This device.
    private let device: OwnDevice
    /// Opens the requests.
    private let requests: KeyRequests
    /// How many requests may wait unsent.
    package let limits: KeyReRequestLimits

    /// A job asking for `device` through `creator`'s intents under `policy`.
    package init(device: OwnDevice, creator: IntentCreator, policy: KeyRequestPolicy, limits: KeyReRequestLimits = .standard) {
        self.device = device
        requests = KeyRequests(device: device, creator: creator, policy: policy)
        self.limits = limits
    }

    /// A chunk while a pass is marked and fewer than `inFlight` requests wait unsent: how many it may open.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<Int> {
        guard !(try JobMarks.next(job: Self.name, limit: 1, in: snapshot)).isEmpty else {
            return .drained
        }
        let unsent = try snapshot.query(UnsentCount.all, NoBindings()).first ?? 0
        let room = limits.inFlight - Int(clamping: unsent)
        return room > 0 ? .chunk(room) : .drained
    }

    /// Nothing off the transaction.
    package func compute(_ plan: Int) async throws(JobFailure) -> Int {
        plan
    }

    /// Opens a request for each of the next `budget` unreadable sessions that have none; ends the pass when none is
    /// left or nobody could answer.
    package func commit(_ budget: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let sessions = try txn.query(ReRequestQuery.unasked, Int64(budget))
        guard !sessions.isEmpty, case .ownDevices = requests.policy, try !OwnTrustedDevices.others(of: device, in: txn).isEmpty else {
            try JobMarks.remove(job: Self.name, item: KeyReRequests.pass, in: &txn)
            return .drained
        }
        var opened = 0
        for unasked in sessions {
            guard let session = try? MegolmSessionId(unasked.session), case .interned(let room) = try txn.identifier(of: unasked.room) else {
                continue
            }
            try requests.ensure(session, room: room, roomNid: unasked.room, in: &txn)
            opened += 1
        }
        Log.crypto.info("key requests opened again: \(opened, privacy: .public) sessions in this chunk")
        guard opened > 0 else {
            try JobMarks.remove(job: Self.name, item: KeyReRequests.pass, in: &txn)
            return .drained
        }
        return .progressed(processed: opened)
    }
}

/// How many key requests a pass lets wait unsent.
package struct KeyReRequestLimits: Sendable, Equatable {
    /// Requests opened and not yet sent.
    package let inFlight: Int

    /// Limits of their parts.
    package init(inFlight: Int) {
        self.inFlight = inFlight
    }

    /// 25 unsent at a time: 25 to-device messages per 10-second wait at most, about 150 sessions a minute, so a
    /// history of a thousand sessions is asked for within minutes and never in one burst.
    package static let standard = KeyReRequestLimits(inFlight: 25)
}

/// One unreadable session no request covers.
struct UnaskedSession: SQLRowDecodable, Sendable {
    /// The session ID.
    let session: String
    /// A room it was used in.
    let room: RoomNid

    /// Decodes `session_id, room_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        session = try row.text(0)
        do {
            room = try RoomNid(try row.int64(1))
        } catch {
            throw .corruptRow(RowLocation(module: .e2ee, column: "undecryptable.room_nid", defect: .outOfRange))
        }
    }
}

/// The pass's reads.
private enum ReRequestQuery: StoreQuery {
    /// Unreadable sessions with a reason another device's answer can cure and no request row, at most the bound.
    case unasked

    /// The limit.
    typealias Bindings = Int64
    /// The session and a room.
    typealias Row = UnaskedSession

    /// The SQL: reasons 1 (key not yet received), 2 (sent before this device), 7 (ratcheted past the index).
    var sql: StaticString {
        """
        SELECT u.session_id, min(u.room_nid) FROM undecryptable AS u
        WHERE u.session_id IS NOT NULL AND u.reason IN (1, 2, 7)
          AND NOT EXISTS (SELECT 1 FROM key_request AS k WHERE k.session_id = u.session_id)
        GROUP BY u.session_id ORDER BY u.session_id LIMIT ?
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// How many requests wait unsent.
private enum UnsentCount: StoreQuery {
    /// Pending requests.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM key_request WHERE state = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The pass's writes.
private enum ReRequestStatement: StoreStatement {
    /// Deletes the sent and cancelled requests of sessions still unreadable.
    case clearAnswered

    /// None.
    typealias Bindings = NoBindings

    /// The SQL: states 2 (sent) and 4 (cancelled).
    var sql: StaticString {
        """
        DELETE FROM key_request
        WHERE state IN (2, 4) AND session_id IN (SELECT session_id FROM undecryptable WHERE session_id IS NOT NULL)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
