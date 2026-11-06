internal import FabricCore
internal import FabricCrypto
package import FabricStore
package import FabricWork
internal import Synchronization
internal import os

/// `e2ee.salvageRetired` (EI 1.11; PLAN W12.5): carries the inbound Megolm sessions and the verified pins of the user's
/// retired stores into the new store, so history stays readable after "Sign in again" and reaches the backup.
///
/// Each source runs once through `retired_salvage`: `prepareChunk` plans the first source that is not `done` or
/// `unreadable`, from its cursor; `compute` opens the source with its own key (`RetiredSalvageSources.open`) and reads
/// the next chunk of sessions after the cursor (500, `SalvageChunkSize.standard`); `commit` merges them by EI 1.21's
/// single upsert with provenance `imported(.retiredStore)` (waiting events decrypt within EI 1.20's cap, the rest as `redecrypt_mark`;
/// `backed_up_gen` stays NULL, so the backup takes them), and writes the cursor in the same transaction. A kill, a yield
/// or a failed chunk repeats from the cursor; a merge of a copy the store already holds changes nothing, so a repeated
/// chunk imports nothing twice.
///
/// The last chunk records `done` only once the source's previous owner can no longer commit to it (build note d): a
/// yielding owner may still finish a `/sync` response carrying room keys only the old device received, so while its
/// `owner.lock` is held the last chunk commits what it read and leaves the source `running`, and a chunk with nothing new
/// fails as transient, waits out the maintenance backoff and is planned again in the same lease. The check is read
/// before the last rows, so the rows it reads after a free lock include everything the old owner committed. The last
/// chunk of a source this Mac created copies its verified pins of other users where the new store pins the same key or
/// none (`IdentityPins.adoptVerified`, marking `trust`, so `heldVerificationsSigned` is re-checked after the commit and
/// signs them) and queries their keys; a source retired `copiedFromAnotherMac` gives its sessions only.
///
/// The crash point `salvage.beforeCommit(k)` is reached at the k-th commit of this lease, before its writes (`fail`
/// fails the chunk with an injected store failure). App only, member owners only, priority 3.
///
/// ```swift
/// try jobs.register(SalvageRetiredJob(own: own, sources: sources, decryption: decryption, creator: creator, chunk: context.salvageChunk))
/// ```
package struct SalvageRetiredJob: DeferredJob {
    /// `e2ee.salvageRetired`.
    package static let name = JobName("e2ee.salvageRetired")
    /// The app only, so the agent stays light.
    package static let drainPolicy = DrainPolicy.appOnly
    /// Level 3, as the key import.
    package static let priority = JobPriority.elevated
    /// This device.
    private let own: OwnDevice
    /// The user's retired stores.
    private let sources: any RetiredSalvageSources
    /// The inbound merge and late keys.
    private let decryption: DecryptionService
    /// Queries the keys of the users whose pins were copied.
    private let creator: IntentCreator
    /// The commits of this lease, numbering the crash point.
    private let commits = CommitCount()
    /// Sessions merged per transaction: `standard` unless a test passes fewer, read by the tests that pin the default.
    package let chunk: SalvageChunkSize

    /// A job salvaging `sources` into `own`'s store through `decryption` in transactions of `chunk` (production's 500
    /// when none is given), querying keys through `creator`.
    package init(
        own: OwnDevice, sources: any RetiredSalvageSources, decryption: DecryptionService, creator: IntentCreator, chunk: SalvageChunkSize = .standard
    ) {
        self.own = own
        self.sources = sources
        self.decryption = decryption
        self.creator = creator
        self.chunk = chunk
    }

    /// The first source that is not finished, from its cursor.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<SalvagePlan> {
        for source in sources.sources {
            switch try RetiredSalvageRecords.progress(of: source.account, in: snapshot) {
            case .finished: continue
            case .notStarted: return .chunk(SalvagePlan(source: source, cursor: 0))
            case .running(let after, _): return .chunk(SalvagePlan(source: source, cursor: after))
            }
        }
        return .drained
    }

    /// Opens the source and reads the next page, and the pins when the page is its last one.
    package func compute(_ plan: SalvagePlan) async throws(JobFailure) -> SalvageChunk {
        let readers: ReaderPool
        switch await sources.open(plan.source) {
        case .readers(let pool):
            readers = pool
        case .notNow:
            throw .classified(.storageTransient)
        case .unreadable:
            Log.backup.notice("a retired store cannot be read for salvage; its history stays readable there")
            return .unreadable(plan)
        }
        let ownerMayCommit = await sources.previousOwnerMayCommit(plan.source)
        let owner = own.user
        let copiesPins = plan.source.pins == .copied
        let limit = chunk.sessions
        let read: SalvageRead
        do {
            read = try await readers.read { snapshot throws(StoreFailure) in
                let page = try SalvageSourceReader.sessions(after: plan.cursor, limit: limit, in: snapshot)
                let pins = copiesPins && page.read < limit ? try SalvageSourceReader.verifiedPins(except: owner, in: snapshot) : []
                return SalvageRead(page: page, pins: pins)
            }.value
        } catch {
            Log.backup.notice("a retired store's sessions could not be read now: \(String(describing: error), privacy: .public)")
            throw .classified(.storageTransient)
        }
        guard read.page.read < limit else {
            return .merge(SalvageBatch(plan: plan, sessions: read.page.sessions, cursor: read.page.last, end: .open))
        }
        guard ownerMayCommit else {
            return .merge(SalvageBatch(plan: plan, sessions: read.page.sessions, cursor: read.page.last, end: .done(read.pins)))
        }
        guard read.page.read > 0 else {
            Log.backup.info("a retired store's previous owner may still commit; its salvage waits")
            throw .classified(.storageTransient)
        }
        return .merge(SalvageBatch(plan: plan, sessions: read.page.sessions, cursor: read.page.last, end: .open))
    }

    /// Merges the page, copies the pins of a finished source, and writes the cursor and the state.
    package func commit(_ chunk: SalvageChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let index = commits.next()
        if CrashPoint("salvage.beforeCommit", index: index).reach() == .fail {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "injected at salvage.beforeCommit(\(index))"))
        }
        switch chunk {
        case .unreadable(let plan):
            try RetiredSalvageRecords.record(plan.source.account, cursor: plan.cursor, state: .unreadable, merged: 0, in: &txn)
            return .progressed(processed: 0)
        case .merge(let batch):
            let merged = try merge(batch.sessions, in: &txn)
            let state: SalvageState
            switch batch.end {
            case .open:
                state = .running
            case .done(let pins):
                try adopt(pins, in: &txn)
                state = .done
            }
            try RetiredSalvageRecords.record(batch.plan.source.account, cursor: batch.cursor, state: state, merged: Int64(merged), in: &txn)
            return .progressed(processed: batch.sessions.count)
        }
    }

    /// Logs the finished source.
    package func committed(_ chunk: SalvageChunk) {
        if case .merge(let batch) = chunk, case .done = batch.end {
            Log.backup.notice("a retired store's salvage finished")
        }
    }

    /// Merges `sessions` with provenance `imported(.retiredStore)`; returns how many were stored or improved.
    private func merge(_ sessions: [SalvagedSession], in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        var waiting = WaitingSessions()
        var merged = 0
        var rejected = 0
        for session in sessions {
            let copy = InboundCopy(
                state: session.state, room: try txn.intern(session.room),
                sender: InboundSender(curve: session.senderCurve, user: try txn.intern(session.senderUser), claimedEd25519: session.claimedEd25519),
                provenance: .imported(.retiredStore), sharedHistory: session.sharedHistory)
            switch try decryption.merge(copy, waiting: &waiting, in: &txn) {
            case .stored, .improved, .authenticated: merged += 1
            case .unchanged: break
            case .rejected: rejected += 1
            }
        }
        _ = try decryption.decryptWaiting(waiting, in: &txn)
        if rejected > 0 {
            Log.backup.notice("salvage refused \(rejected, privacy: .public) sessions that contradict the held ones")
        }
        return merged
    }

    /// Copies the source's verified pins where this store pins the same key or none, and queries their users' keys.
    private func adopt(_ pins: [SalvagedPin], in txn: inout WriteTransaction) throws(StoreFailure) {
        var adopted: [UserId] = []
        for pin in pins {
            if case .written = try IdentityPins.adoptVerified(pin.user, master: pin.masterKey, in: &txn) {
                adopted.append(pin.user)
            }
        }
        guard !adopted.isEmpty else {
            return
        }
        let tracker = DeviceTracker(creator: creator)
        _ = try tracker.track(adopted, in: &txn)
        _ = try tracker.markDirty(adopted, in: &txn)
    }
}

/// How many sessions one `e2ee.salvageRetired` transaction merges (EI 1.11): 500 in production, fewer where a test
/// kills a salvage at each of several chunk commits without seeding hundreds of sessions (run-17 CR-LIFECYCLE). A
/// source ends with the first page shorter than the chunk.
package struct SalvageChunkSize: Sendable, Hashable {
    /// Production's chunk.
    package static let standard = SalvageChunkSize(sessions: 500)

    /// Sessions per transaction, at least one.
    package let sessions: Int

    /// A chunk of `sessions` sessions; fewer than one is read as one, since a chunk that merges nothing never ends.
    package init(sessions: Int) {
        self.sessions = max(sessions, 1)
    }
}

/// The source and cursor of one chunk.
package struct SalvagePlan: Sendable {
    /// The source.
    let source: SalvageSource
    /// Its last merged `session_nid`.
    let cursor: Int64
}

/// What one chunk read.
package enum SalvageChunk: Sendable {
    /// Sessions to merge, and whether the source ends with them.
    case merge(SalvageBatch)
    /// The source can never be read.
    case unreadable(SalvagePlan)
}

/// One page to merge. Unloggable: it holds ratchets.
package struct SalvageBatch: Sendable, CustomReflectable {
    /// The chunk's plan.
    let plan: SalvagePlan
    /// The page's sessions.
    let sessions: [SalvagedSession]
    /// The cursor after them.
    let cursor: Int64
    /// Whether the source ends here.
    let end: SalvageEnd

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Whether a page ends its source.
enum SalvageEnd: Sendable {
    /// More pages follow, or the previous owner may still commit.
    case open
    /// The source ends, with the pins to copy.
    case done([SalvagedPin])
}

/// One read of a source.
private struct SalvageRead: Sendable {
    /// The page.
    let page: SalvagePage
    /// The pins, read with the last page of a source whose pins are copied.
    let pins: [SalvagedPin]
}

/// The commits of one job instance (one lease), counted from 1.
private final class CommitCount: Sendable {
    /// The commits so far.
    private let count = Mutex(0)

    /// The number of the commit that starts now.
    func next() -> Int {
        count.withLock { value in
            value += 1
            return value
        }
    }
}
