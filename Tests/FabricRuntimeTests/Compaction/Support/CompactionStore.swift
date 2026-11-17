import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricWork
import Foundation
import Synchronization

/// One owned account store with every module of the production composition, the projections the eviction must keep
/// consistent (relations, summaries, counts, the notification ledger, search) and EI's decryption service, written only
/// through production writers: room state through `RoomStateIngest`, events through `TimelineMerge` at the live end
/// (spaced page boundaries from each batch's `prev_batch`) and into gaps, decryption through `CryptoIngest`.
///
/// The compaction job under test is the one the runtime registers (`AccountCompaction`), over the real participants.
///
/// The store is cloned from the process's template (`StoreTemplates`) and a store may record its sync page boundaries
/// closer together than production's 100 items (`spacing`), so a test sees several pages with a few dozen events rather
/// than putting hundreds through every projection; production's constants are pinned by `CompactionConstantsTests`.
struct CompactionStore: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// Another member.
    static let alice = try! UserId("@alice:example.org")
    /// Carol, who joins by a third-party invitation.
    static let carol = try! UserId("@carol:example.org")
    /// The account's key.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// The store's location.
    let store: StoreLocation
    /// The owner's writer.
    let writer: FencedWriter
    /// Reader connections.
    let readers: ReaderPool
    /// EI's ingest, whose decryption service the participants use.
    let crypto: CryptoIngest
    /// The projections the writer runs, which the projection audit compares with their rebuilds.
    let registry: ProjectionRegistry
    /// How far apart the merge records the boundaries of sync batches, and the size of `history`'s batches.
    let spacing: PageBoundarySpacing

    /// A new store under a scratch folder, cloned from the template of the production composition's modules, whose
    /// sync batches record a page boundary at most every `spacing` items.
    static func make(named name: String = "compaction", spacing: PageBoundarySpacing = .standard) async throws -> CompactionStore {
        try await create(at: try TestScratch.newFolder(named: name), spacing: spacing)
    }

    /// A new store in the empty folder `root` (a crash matrix's seed), cloned from the template as `make` does.
    static func create(at root: URL, spacing: PageBoundarySpacing = .standard) async throws -> CompactionStore {
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        _ = try await StoreTemplates.createAccountStore(store, modules: try AccountComposition.accountModules(), creator: .app)
        return try await open(at: root, spacing: spacing)
    }

    /// The store in `root`, owned again with a new lease, writer and readers, as the next process to open it does.
    /// `checkpoints` is the writer's background checkpointing (a crash world passes `.manual`, so nothing writes the
    /// files between its boundaries).
    static func open(
        at root: URL, spacing: PageBoundarySpacing = .standard, checkpoints: CheckpointPolicy = .standard
    ) async throws -> CompactionStore {
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        let modules = try AccountComposition.accountModules()
        let keys = FixtureSealingKey()
        let plaintext = DecryptedRelationPlaintext()
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item")
        let registry = try ProjectionRegistry([
            RelationsIndex(ownUser: me, plaintext: plaintext), RoomSummary(ownUser: me, plaintext: plaintext, previewWords: words),
            UnreadCounts(account: me, plaintext: plaintext),
            NotificationLedger(
                configuration: LedgerConfiguration(
                    account: me, accountKey: account, plaintext: plaintext,
                    authenticity: StoredMessageAuthenticity(device: OwnDevice(user: me, device: try DeviceId("COMPACT"), account: account)),
                    homeserverClock: UnknownHomeserverClock(), vocabulary: words)),
            SearchIndex(ownUser: me, plaintext: DecryptedPayloadSearchSource(), clock: FixedSearchReceiveClock(ServerInstant(milliseconds: 1_800_000_000_000))),
        ])
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: registry, sealing: keys, feed: ChangeFeed(), checkpoints: checkpoints)
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        let own = OwnDevice(user: me, device: try DeviceId("COMPACT"), account: account)
        let crypto = CryptoIngest(
            device: own, creator: IntentCreator(kinds: IntentKindRegistry()),
            sources: DecryptionSources(events: StoredEncryptedEvents(), membership: VisibleMembership(), relevance: MutedRelevance(), backup: KeyBackupStatus()))
        return CompactionStore(store: store, writer: writer, readers: readers, crypto: crypto, registry: registry, spacing: spacing)
    }

    /// The compaction job the runtime registers, under `policy`, with the homeserver at `now`.
    func job(policy: CompactionPolicy, now: ServerInstant = ServerInstant(milliseconds: 1_800_000_000_000)) -> CompactionJob {
        AccountCompaction.job(
            account: Self.me, decryption: crypto.decryption, clock: StoppedHomeserverClock(instant: now),
            checkpointer: WALCheckpointer(writer: writer, profile: .host), policy: policy)
    }

    /// The policy of the tests: the user's 4 GB replaced by `budget`, every room evictable, `kept` newest events, a run
    /// due every `periodCommits` commits, participants' waits honoured however far past the one-byte budget the store
    /// is unless `waitAllowancePercent` is given, and chunks of at most `eventsPerChunk` events and `rowsPerChunk` rows, 20 and
    /// 50 unless given (production's 200 and 500 are pinned by `CompactionConstantsTests`), so a run of a few hundred
    /// rows already takes several chunks.
    static func policy(
        budget: Int64 = 1, kept: Int = 5_000, periodCommits: Int64 = CompactionPolicy.standard.periodCommits,
        eventsPerChunk: Int = 20, rowsPerChunk: Int = 50, waitAllowancePercent: Int = Int.max
    ) -> CompactionPolicy {
        CompactionPolicy(
            keptNewestEvents: kept, evictableRooms: .every, budget: .fixed(try! StoreBytes(budget)),
            periodCommits: periodCommits, eventsPerChunk: eventsPerChunk, rowsPerChunk: rowsPerChunk,
            negativeFetchCommits: CompactionPolicy.standard.negativeFetchCommits, waitAllowancePercent: waitAllowancePercent)
    }

    /// A spacing of `items` sync items, for `make(spacing:)`.
    static func spacing(_ items: Int64) -> PageBoundarySpacing {
        try! PageBoundarySpacing(items: items)
    }

    /// Joins `room` with the account and Alice joined, and `extraMembers` more members (`@m<k>:example.org`) whose
    /// member events are state the room keeps.
    func join(_ room: RoomId, extraMembers: Int = 0) async throws {
        let local = Self.local(of: room)
        var state = [
            try Self.event(#"{"event_id":"$\#(local)-create","type":"m.room.create","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#, in: room)
        ]
        let extra = try (0..<extraMembers).map { try UserId("@m\($0):example.org") }
        for (index, user) in ([Self.me, Self.alice] + extra).enumerated() {
            state.append(
                try Self.event(
                    #"{"event_id":"$\#(local)-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
                    in: room))
        }
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: Self.me)
        try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Places `count` messages from Alice at the live end in sync batches of `batch` events (the store's spacing unless
    /// given), each batch with the `prev_batch` `<prefix>-p<k>`; returns the event IDs oldest first.
    @discardableResult
    func history(_ count: Int, prefix: String, in room: RoomId, batch: Int? = nil) async throws -> [EventId] {
        let messages = (0..<count).map { TestEvent.message("$\(prefix)\($0)", body: "\(prefix) word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        try await syncBatches(messages, prefix: prefix, in: room, batch: batch)
        return try messages.map { try EventId($0.id) }
    }

    /// Places `count` messages from Alice encrypted by `session` (continuing its indexes) at the live end in sync
    /// batches of `batch` events (the store's spacing unless given), delivers the session's inbound copy at index 0 the
    /// first time (`deliverFrom`), and decrypts them with `CryptoIngest`; returns the event IDs oldest first.
    @discardableResult
    func encryptedHistory(
        _ count: Int, prefix: String, in room: RoomId, session: inout MegolmOutboundState, deliverFrom initial: MegolmOutboundState?,
        batch: Int? = nil
    ) async throws -> [EventId] {
        let events = try Self.encryptedMessages(count, prefix: prefix, in: room, session: &session)
        try await syncBatches(events, prefix: prefix, in: room, batch: batch)
        try await decrypt(events, in: room, deliverFrom: initial)
        return try events.map { try EventId($0.id) }
    }

    /// `count` messages from Alice encrypted by `session` (continuing its indexes), `$<prefix><k>` sent at
    /// 1_700_000_300_000 + k ms, for a test that places them with other events in the same sync batches before
    /// `decrypt` runs over them.
    static func encryptedMessages(_ count: Int, prefix: String, in room: RoomId, session: inout MegolmOutboundState) throws -> [TestEvent] {
        let sessionId = try FabricCore.MegolmSessionId(session.sessionId.value)
        var events: [TestEvent] = []
        for index in 0..<count {
            let payload: JSONValue = [
                "type": "m.room.message", "content": ["msgtype": "m.text", "body": .string("\(prefix) secret\(index)")], "room_id": room.jsonValue(),
            ]
            let encryption = try Megolm.encrypt(session, payload.encoded())
            session = encryption.successor
            let content = EncryptedEventContent(payload: .megolm(MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: sessionId)))
            events.append(
                TestEvent(
                    id: "$\(prefix)\(index)", sender: Self.alice, type: "m.room.encrypted", content: String(decoding: content.jsonValue().encoded(), as: UTF8.self),
                    timestamp: 1_700_000_300_000 + Int64(index)))
        }
        return events
    }

    /// Delivers the inbound copy of `initial` at index 0 when given, then decrypts the stored encrypted `events` with
    /// `CryptoIngest` in one more transaction, as the sync that placed them would: what no held session opens is
    /// recorded undecryptable.
    func decrypt(_ events: [TestEvent], in room: RoomId, deliverFrom initial: MegolmOutboundState?) async throws {
        let decryption = crypto.decryption
        if let initial {
            let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: initial), at: MessageIndex(0)))
            let secrets = try OlmAccountSecrets.generate()
            let version = try BackupVersion("1")
            try await write { txn throws(StoreFailure) in
                let sender = InboundSender(curve: secrets.identityKey.publicKey, user: try txn.intern(Self.alice), claimedEd25519: secrets.signingKey.publicKey)
                _ = try decryption.deliver(
                    [InboundCopy(state: state, room: try txn.intern(room), sender: sender, provenance: .backup(version), sharedHistory: .notShared)],
                    in: &txn)
            }
        }
        let crypto = self.crypto
        let ids = try events.map { try EventId($0.id) }
        let contents = try events.map { try EncryptedEventContent(json: try JSONDocument.parse(Array($0.content.utf8)).root) }
        try await write { txn throws(StoreFailure) in
            var refs: [EncryptedEventRef] = []
            for (id, content) in zip(ids, contents) {
                guard case .interned(let reference) = try txn.lookup(id) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "an encrypted test event is not stored"))
                }
                refs.append(EncryptedEventRef(nid: reference.nid, id: id, sender: Self.alice, originServerTimestamp: ServerInstant(milliseconds: 1_700_000_300_000), content: content))
            }
            _ = try crypto.decryptRoomEvents(refs, room: room, prepared: .none, in: &txn)
        }
    }

    /// Places `events` at the live end in sync batches of `batch` events (the store's spacing unless given) with
    /// `prev_batch` `<prefix>-p<k>`; the first batch is `limited` when asked, so the merge records a gap before it.
    func syncBatches(
        _ events: [TestEvent], prefix: String, in room: RoomId, batch given: Int? = nil, firstLimited: LimitedFlag = .notLimited
    ) async throws {
        let batch = given ?? Int(spacing.items)
        let spacing = spacing
        var start = 0
        var index = 0
        while start < events.count {
            let slice = Array(events[start..<min(start + batch, events.count)])
            let edges = SyncTimelineEdges(
                limited: index == 0 ? firstLimited : .notLimited, prevBatch: try PaginationToken("\(prefix)-p\(index)"), requestedLimit: try TimelineLimit(10_000),
                since: try SyncToken("\(prefix)-s\(index)"), epoch: 1)
            let batchEvents = try slice.map { try $0.batchEvent(in: room) }
            let merged = try ServerOrderedBatch(room: room, events: batchEvents, arrival: .liveSync, edges: .sync(edges))
            let origin = CommitOrigin.syncBatch(
                TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
            _ = try await writer.write(origin, context: Self.context) { txn throws(StoreFailure) in
                try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                    let evidence = ContinuityEvidence.ofSync(edges, eventCount: merged.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                    guard case .applied = try TimelineMerge.apply(merged, at: .liveEnd, evidence: evidence, spacing: spacing, in: &txn) else {
                        throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a live-end merge found no site"))
                    }
                }
            }
            start += batch
            index += 1
        }
    }

    /// Applies a `/messages` page (newest first on the wire) into `gap` going back, with `end` when given.
    func page(_ events: [TestEvent], into gap: GapID, end: String?, in room: RoomId) async throws -> MergeReport {
        let oldestFirst = try events.map { try $0.batchEvent(in: room) }
        let batch = try ServerOrderedBatch(room: room, events: oldestFirst, arrival: .pagination, edges: .page)
        let evidence = ContinuityEvidence.paginationResponse(end: try end.map { try PaginationToken($0) }, bound: .unbounded)
        return try await writer.write(.pagination(TraceID.random(), .visibleGap(room)), context: Self.context) { txn throws(StoreFailure) in
            guard case .applied(let report) = try TimelineMerge.apply(batch, at: .gap(gap, .backward), evidence: evidence, in: &txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the page's gap is gone"))
            }
            return report
        }.value
    }

    /// Records the account's own `m.read` receipt at `event`, resolved at its key in the main sequence.
    func read(upTo event: EventId, in room: RoomId) async throws {
        try await receipt(of: Self.me, at: event, in: room)
    }

    /// Records `reader`'s unthreaded `m.read` receipt at `event`, resolved at its key in the main sequence.
    func receipt(of reader: UserId, at event: EventId, in room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let user = try txn.intern(reader)
            guard case .interned(let reference) = try txn.lookup(event) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the read event is not stored"))
            }
            try txn.execute(TestReceiptWrite.ownRead, Parameters(roomNid, user, reference.nid), effect: .changes([.receipts: [.room(room)]]))
        }
    }

    /// Applies the account's own `m.read` receipt at `event` with `thread_id` set to `thread` (`main` or a thread root's
    /// ID) through `ReceiptIngest`, as a sync batch's receipts arrive.
    func read(upTo event: EventId, in room: RoomId, threadID thread: String) async throws {
        let json = #"{"\#(event.rawValue)":{"m.read":{"\#(Self.me.rawValue)":{"ts":1700000000000,"thread_id":"\#(thread)"}}}}"#
        let entries = ReceiptEntry.entries(of: try EventContentView(try JSONDocument.parse(Array(json.utf8)).root)).compactMap {
            decoded -> ReceiptEntry? in
            guard case .valid(let entry, _) = decoded else {
                return nil
            }
            return entry
        }
        try await write { txn throws(StoreFailure) in try ReceiptIngest(account: Self.me).apply(entries, room: room, in: &txn) }
    }

    /// Records the unthreaded `m.read` receipts of `count` members (`@r<k>:example.org`) at `event` in one transaction,
    /// as a large room's receipts arrive.
    func receipts(ofMembers count: Int, at event: EventId, in room: RoomId) async throws {
        let readers = try (0..<count).map { try UserId("@r\($0):example.org") }
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            guard case .interned(let reference) = try txn.lookup(event) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the read event is not stored"))
            }
            for reader in readers {
                let user = try txn.intern(reader)
                try txn.execute(TestReceiptWrite.ownRead, Parameters(roomNid, user, reference.nid), effect: .changes([.receipts: [.room(room)]]))
            }
        }
    }

    /// Ends every notification gap fill, as a finished fill does (PN 1.7.7): the ledger opened one for the gap the
    /// first sync batch left before the history.
    func endGapWork() async throws {
        try await write { txn throws(StoreFailure) in try txn.execute(TestGapWorkDelete.all, NoBindings(), effect: .bookkeeping) }
    }

    /// Sets `room`'s notification horizon at `event`'s key (cause `joined`).
    func setHorizon(of room: RoomId, at event: EventId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            guard case .interned(let reference) = try txn.lookup(event) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the horizon event is not stored"))
            }
            try txn.execute(TestNotifyWrite.horizon, Parameters(roomNid, reference.nid.value), effect: .bookkeeping)
        }
    }

    /// `room`'s horizon key and cause code.
    func horizon(of room: RoomId) async throws -> HorizonProbeRow? {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(HorizonProbe.ofRoom, room.rawValue).first }
    }

    /// Opens a notification gap fill on `gap` of `room` (PN's work row).
    func openGapWork(on gap: Int64, in room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(TestNotifyWrite.gapWork, Parameters(roomNid, gap), effect: .bookkeeping)
        }
    }

    /// Prunes every notification candidate, as `notify.prune` does once they are old enough (PN 1.7.1).
    func pruneCandidates() async throws {
        try await write { txn throws(StoreFailure) in try txn.execute(TestNotifyDelete.candidates, NoBindings(), effect: .bookkeeping) }
    }

    /// Records a fetch-by-ID outcome for `event` in `room` (DC 8.8).
    func recordFetch(of event: EventId, in room: RoomId, outcome: FetchOutcome, atCommit commit: Int64) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(TestFetchWrite.row, Parameters(roomNid, event.rawValue, outcome, commit), effect: .bookkeeping)
        }
    }

    /// Writes one row of `room` that names `event` the way `row` does, as that table's writer would have; a row that names
    /// a second event (a threaded receipt's or marker's position, a summary's root) names `other` there, so `event` is
    /// named only by the one column `row` stands for.
    func name(_ event: EventId, by row: KeptNamingRow, alongside other: EventId, in room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            guard case .interned(let named) = try txn.lookup(event), case .interned(let second) = try txn.lookup(other) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a named event is not stored"))
            }
            switch row.write {
            case .single(let statement): try txn.execute(statement, Parameters(roomNid, named.nid), effect: .bookkeeping)
            case .paired(let statement): try txn.execute(statement, Parameters(roomNid, named.nid, second.nid), effect: .bookkeeping)
            }
        }
    }

    /// Records that the account left `room` and forgot it on the server (the `forget` command's record step).
    func forget(_ room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(TestRoomWrite.left, roomNid, effect: .changes([.membership: [.room(room)]]))
            try ForgottenRooms.schedule(room, in: &txn)
        }
    }

    /// Marks `room` encrypted, its create event standing for the settings event.
    func markEncrypted(_ room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(TestRoomWrite.encrypted, roomNid, effect: .bookkeeping)
        }
    }

    /// A per-room count.
    func count(_ probe: RoomCountProbe, in room: RoomId) async throws -> Int64 {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(probe, room.rawValue).first ?? 0 }
    }

    /// Commits `count` empty transactions (each moves `commit_seq` on).
    func commitEmpty(_ count: Int) async throws {
        for _ in 0..<count {
            try await write { _ throws(StoreFailure) in }
        }
    }

    /// Runs the job until it reports drained; returns the outcomes of the chunks it committed.
    @discardableResult
    func drain(_ job: CompactionJob) async throws -> [JobOutcome] {
        var outcomes: [JobOutcome] = []
        while true {
            let planning = try await readers.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }.value
            guard case .chunk(let plan) = planning else {
                return outcomes
            }
            let output = try await job.compute(plan)
            let outcome = try await writer.write(.job(CompactionJob.name, TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
                try job.commit(output, in: &txn)
            }.value
            outcomes.append(outcome)
            guard outcomes.count < 10_000 else {
                throw CompactionStoreError.neverDrained
            }
        }
    }

    /// Commits the next chunk of `job`, as the drain does; false when the job is drained and nothing was committed.
    func step(_ job: CompactionJob) async throws -> Bool {
        let planning = try await read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let plan) = planning else {
            return false
        }
        let output = try await job.compute(plan)
        _ = try await writer.write(.job(CompactionJob.name, TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            try job.commit(output, in: &txn)
        }
        return true
    }

    /// Commits `chunks` chunks of `job`, fewer when it drains first.
    func commit(_ chunks: Int, chunksOf job: CompactionJob) async throws {
        for _ in 0..<chunks {
            let planning = try await read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
            guard case .chunk(let plan) = planning else {
                return
            }
            let output = try await job.compute(plan)
            _ = try await writer.write(.job(CompactionJob.name, TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
                try job.commit(output, in: &txn)
            }
        }
    }

    /// Runs `job`'s next chunk to the end of its body and then fails its transaction, as a failed `COMMIT` or a process
    /// that dies before it does: the chunk's writes roll back whole while the job's memory has already moved on.
    /// Returns whether there was a chunk to fail.
    func failNextChunk(of job: CompactionJob) async throws -> Bool {
        let planning = try await read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let plan) = planning else {
            return false
        }
        let output = try await job.compute(plan)
        do {
            _ = try await writer.write(.job(CompactionJob.name, TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
                _ = try job.commit(output, in: &txn)
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the chunk's transaction failed before COMMIT"))
            }
        } catch {
            return true
        }
        return false
    }

    /// The items of `room`'s main sequence, oldest first.
    func main(of room: RoomId) async throws -> [MainItem] {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(MainItemsProbe.ofRoom, room.rawValue) }.value
    }

    /// The gap row `gap`.
    func gap(_ gap: Int64) async throws -> GapProbeRow? {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(GapProbe.byID, gap).first }.value
    }

    /// A count of `probe` in a snapshot.
    func count(_ probe: CountProbe) async throws -> Int64 {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(probe, NoBindings()).first ?? 0 }.value
    }

    /// Whether `event` is interned.
    func isInterned(_ event: EventId) async throws -> Bool {
        try await readers.read { snapshot throws(StoreFailure) in
            if case .interned = try snapshot.lookup(event) {
                return true
            }
            return false
        }.value
    }

    /// The integer of `event`, when interned.
    func nid(of event: EventId) async throws -> EventNid? {
        try await readers.read { snapshot throws(StoreFailure) in
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return nil
            }
            return reference.nid
        }.value
    }

    /// Runs `body` in one fenced write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await writer.write(.commandImport(TraceID.random()), context: Self.context, body).value
    }

    /// The projections of `rooms` whose stored rows differ from a rebuild (backbone 2.3's projection audit).
    func audit(_ rooms: [RoomId]) async throws -> [ProjectionMismatch] {
        try await ProjectionAudit(registry: registry, readers: readers).audit(rooms.map(DirtyScope.room)).mismatches
    }

    /// Runs `body` on one snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Releases the writer.
    func release() async {
        await writer.release()
    }

    /// A commit context, at the fixtures' one instant.
    static var context: CommitContext {
        CryptoStore.context
    }

    /// An event of `room` decoded from JSON text.
    static func event(_ json: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room))
    }

    /// The localpart of a room ID.
    static func local(of room: RoomId) -> String {
        String(room.rawValue.dropFirst().prefix { $0 != ":" })
    }
}

/// One event a test places.
struct TestEvent: Sendable {
    /// Its ID.
    let id: String
    /// Its sender.
    let sender: UserId
    /// Its type.
    let type: String
    /// Its content object as JSON text.
    let content: String
    /// Its server timestamp in milliseconds.
    let timestamp: Int64
    /// Its state key; `nil` for an event that is not state.
    var stateKey: String? = nil

    /// A text message from Alice.
    static func message(_ id: String, body: String, at timestamp: Int64) -> TestEvent {
        TestEvent(id: id, sender: CompactionStore.alice, type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(body)"}"#, timestamp: timestamp)
    }

    /// A topic change by Alice: a state event placed in the timeline.
    static func topic(_ id: String, _ topic: String, at timestamp: Int64) -> TestEvent {
        TestEvent(id: id, sender: CompactionStore.alice, type: "m.room.topic", content: #"{"topic":"\#(topic)"}"#, timestamp: timestamp, stateKey: "")
    }

    /// Carol's join, which accepts the third-party invitation of `token`: a member event placed in the timeline.
    static func acceptedInvite(_ id: String, token: String, at timestamp: Int64) -> TestEvent {
        TestEvent(
            id: id, sender: CompactionStore.carol, type: "m.room.member",
            content: #"{"membership":"join","third_party_invite":{"display_name":"c…","signed":{"mxid":"\#(CompactionStore.carol.rawValue)","token":"\#(token)","signatures":{}}}}"#,
            timestamp: timestamp, stateKey: CompactionStore.carol.rawValue)
    }

    /// A text message from Alice in the thread of `root` (`rel_type` `m.thread`), which the main sequence holds and
    /// eviction keeps in place.
    static func threadReply(_ id: String, root: String, body: String, at timestamp: Int64) -> TestEvent {
        TestEvent(
            id: id, sender: CompactionStore.alice, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"\#(body)","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root)"}}"#, timestamp: timestamp)
    }

    /// An edit by Alice of `target` (`m.replace`) whose new text is `body`.
    static func edit(_ id: String, of target: String, body: String, at timestamp: Int64) -> TestEvent {
        TestEvent(
            id: id, sender: CompactionStore.alice, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"* \#(body)","m.new_content":{"msgtype":"m.text","body":"\#(body)"},"m.relates_to":{"rel_type":"m.replace","event_id":"\#(target)"}}"#,
            timestamp: timestamp)
    }

    /// A redaction by Alice of `target` (`redacts` in the content, room version 11).
    static func redaction(_ id: String, of target: String, at timestamp: Int64) -> TestEvent {
        TestEvent(id: id, sender: CompactionStore.alice, type: "m.room.redaction", content: #"{"redacts":"\#(target)"}"#, timestamp: timestamp)
    }

    /// A reaction from Alice to `target`.
    static func reaction(_ id: String, to target: String, at timestamp: Int64) -> TestEvent {
        TestEvent(
            id: id, sender: CompactionStore.alice, type: "m.reaction",
            content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(target)","key":"👍"}}"#, timestamp: timestamp)
    }

    /// The batch form DC merges.
    func batchEvent(in room: RoomId) throws -> BatchEvent {
        let state = stateKey.map { #","state_key":"\#($0)""# } ?? ""
        let json = #"{"event_id":"\#(id)","type":"\#(type)","sender":"\#(sender.rawValue)","origin_server_ts":\#(timestamp),"content":\#(content)\#(state)}"#
        guard case .valid(let event, let raw) = try CompactionStore.event(json, in: room) else {
            throw CompactionStoreError.undecodable(id)
        }
        return BatchEvent(event, raw: raw.bytes)
    }
}

/// Why a fixture step failed.
enum CompactionStoreError: Error {
    /// A test event did not decode.
    case undecodable(String)
    /// The job kept reporting work.
    case neverDrained
}

/// A homeserver clock stopped at one instant.
struct StoppedHomeserverClock: FabricE2EE.HomeserverClock {
    /// The instant.
    let instant: ServerInstant

    /// The instant, known.
    func now() -> Knowledge<ServerInstant> {
        .known(instant)
    }
}

/// Every event was visible to the account when it was sent.
struct VisibleMembership: EventMembershipSource {
    /// Visible.
    func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<MembershipAtEvent>
    {
        .known(.visible)
    }
}

/// No event would notify.
struct MutedRelevance: NotificationRelevance {
    /// Muted.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<EventRelevance>
    {
        .known(.muted)
    }
}

/// One item of a main sequence.
struct MainItem: Sendable, Equatable, SQLRowDecodable {
    /// `ItemKind` code.
    let kind: Int64
    /// The event's ID, for an event item.
    let event: String?
    /// The gap's ID, for a gap item.
    let gap: Int64?
    /// The item's key.
    let key: [UInt8]

    /// Decodes `kind, event_id, gap_id, order_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.int64(0)
        event = try row.optionalText(1)
        gap = try row.optionalInt64(2)
        key = try row.blob(3)
    }
}

/// Reads a room's main items.
enum MainItemsProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// One item.
    typealias Row = MainItem

    /// The SQL.
    var sql: StaticString {
        """
        SELECT i.kind, e.event_id, i.gap_id, i.order_key FROM timeline_item AS i
        JOIN timeline_sequence AS s ON s.sequence_id = i.sequence_id
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        LEFT JOIN event_ref AS e ON e.event_nid = i.event_nid
        WHERE r.room_id = ?1 AND s.role = 1 ORDER BY i.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One gap row.
struct GapProbeRow: Sendable, Equatable, SQLRowDecodable {
    /// `backward_token`.
    let backward: String?
    /// `forward_token`.
    let forward: String?
    /// `cause` code.
    let cause: Int64

    /// Decodes `backward_token, forward_token, cause`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        backward = try row.optionalText(0)
        forward = try row.optionalText(1)
        cause = try row.int64(2)
    }
}

/// Reads a gap row.
enum GapProbe: StoreQuery {
    /// By ID.
    case byID

    /// The gap.
    typealias Bindings = Int64
    /// The row.
    typealias Row = GapProbeRow

    /// The SQL.
    var sql: StaticString { "SELECT backward_token, forward_token, cause FROM timeline_gap WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whole-store counts the assertions read.
enum CountProbe: StoreQuery {
    /// `event` rows.
    case events
    /// `event_ref` rows.
    case eventReferences
    /// Search rows: documents and pending rows (every counted message has exactly one).
    case searchRows
    /// Relation rows.
    case relations
    /// Page boundaries.
    case boundaries
    /// Decrypted payloads.
    case decrypted
    /// Replay-guard rows.
    case indexUses
    /// Inbound sessions.
    case inboundSessions
    /// Gap work rows.
    case gapWork
    /// Notification candidates.
    case candidates
    /// The greatest event integer.
    case maxEventNid
    /// Fetch-by-ID records.
    case fetchRecords
    /// Interning-residue marks (`compaction.interning`): integers kept because a kept row named them.
    case residueMarks
    /// `search_kept` rows: the store's word on searchable messages whose event row is gone (DC 3.6).
    case keptRows
    /// Search rows whose event row is gone.
    case orphanSearchRows
    /// Derived rows whose event row is gone (relations, effective content, thread assignments, decrypted payloads).
    case orphanDerivedRows

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .events: "SELECT count(*) FROM event"
        case .eventReferences: "SELECT count(*) FROM event_ref"
        case .searchRows: "SELECT (SELECT count(*) FROM search_doc) + (SELECT count(*) FROM search_pending)"
        case .relations: "SELECT count(*) FROM event_relation"
        case .boundaries: "SELECT count(*) FROM timeline_page_boundary"
        case .decrypted: "SELECT count(*) FROM decrypted_event"
        case .indexUses: "SELECT count(*) FROM megolm_index_use"
        case .inboundSessions: "SELECT count(*) FROM inbound_megolm"
        case .gapWork: "SELECT count(*) FROM notify_gap_work"
        case .candidates: "SELECT count(*) FROM notify_candidate"
        case .maxEventNid: "SELECT max(event_nid) FROM event_ref"
        case .fetchRecords: "SELECT count(*) FROM event_fetch"
        case .residueMarks: "SELECT count(*) FROM job_mark WHERE job = 'compaction.interning'"
        case .keptRows: "SELECT count(*) FROM search_kept"
        case .orphanSearchRows:
            """
            SELECT (SELECT count(*) FROM search_pending AS p WHERE NOT EXISTS (SELECT 1 FROM event AS e WHERE e.event_nid = p.event_nid))
              + (SELECT count(*) FROM search_doc AS d WHERE NOT EXISTS (SELECT 1 FROM event AS e WHERE e.event_nid = d.event_nid))
            """
        case .orphanDerivedRows:
            """
            SELECT (SELECT count(*) FROM event_relation AS r WHERE NOT EXISTS (SELECT 1 FROM event AS e WHERE e.event_nid = r.relating_nid))
              + (SELECT count(*) FROM event_effective AS f WHERE NOT EXISTS (SELECT 1 FROM event AS e WHERE e.event_nid = f.event_nid))
              + (SELECT count(*) FROM event_thread AS t WHERE NOT EXISTS (SELECT 1 FROM event AS e WHERE e.event_nid = t.event_nid))
              + (SELECT count(*) FROM decrypted_event AS d WHERE NOT EXISTS (SELECT 1 FROM event AS e WHERE e.event_nid = d.event_nid))
              + (SELECT count(*) FROM timeline_item AS i WHERE i.kind = 1 AND NOT EXISTS (SELECT 1 FROM event AS e WHERE e.event_nid = i.event_nid))
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the account's own unthreaded `m.read` receipt at a placed event.
enum TestReceiptWrite: StoreStatement {
    /// The receipt.
    case ownRead

    /// Room, user, event.
    typealias Bindings = Parameters<RoomNid, UserNid, EventNid>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO receipt (room_nid, user_nid, receipt_type, raw_type, thread, thread_root_nid, event_nid, receipt_ts,
                                        resolved_key, updated_commit)
        SELECT ?1, ?2, 1, 'm.read', 1, -1, ?3, NULL, order_key, 0 FROM timeline_item WHERE event_nid = ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes every notification gap work row.
enum TestGapWorkDelete: StoreStatement {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM notify_gap_work" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// One horizon row.
struct HorizonProbeRow: Sendable, Equatable, SQLRowDecodable {
    /// The key.
    let key: [UInt8]
    /// The cause code.
    let cause: Int64

    /// Decodes `horizon_key, cause`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.blob(0)
        cause = try row.int64(1)
    }
}

/// Reads a room's horizon.
enum HorizonProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The row.
    typealias Row = HorizonProbeRow

    /// The SQL.
    var sql: StaticString {
        "SELECT h.horizon_key, h.cause FROM notify_horizon AS h JOIN room_ref AS r ON r.room_nid = h.room_nid WHERE r.room_id = ?1"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Writes PN's rows directly, as the ledger would have.
enum TestNotifyWrite: StoreStatement {
    /// A horizon at a placed event's key.
    case horizon
    /// An open gap work row on a gap.
    case gapWork

    /// The room and the event or gap.
    typealias Bindings = Parameters<RoomNid, Int64>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .horizon:
            """
            INSERT OR REPLACE INTO notify_horizon (room_nid, horizon_key, cause, set_commit, membership_epoch)
            SELECT ?1, order_key, 3, 0, 1 FROM timeline_item WHERE event_nid = ?2
            """
        case .gapWork:
            """
            INSERT INTO notify_gap_work (intent_id, room_nid, gap_id, gap_key, priority, origin_commit, pages_done, episode)
            SELECT randomblob(16), ?1, gap_id, order_key, 3, 0, 0, NULL FROM timeline_item WHERE gap_id = ?2
            """
        }
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Deletes PN's rows directly.
enum TestNotifyDelete: StoreStatement {
    /// Every candidate.
    case candidates

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM notify_candidate" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Writes a fetch-by-ID record.
enum TestFetchWrite: StoreStatement {
    /// One record.
    case row

    /// Room, event ID, outcome, commit.
    typealias Bindings = Parameters<RoomNid, String, FetchOutcome, Int64>

    /// The SQL.
    var sql: StaticString {
        "INSERT OR REPLACE INTO event_fetch (room_nid, event_id, outcome, attempts, recorded_commit) VALUES (?1, ?2, ?3, 1, ?4)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The kept rows of DC 16 "Deleted rows" that name an event's integer, one per column `EventPurge` seeks, so a test can
/// leave an evicted event named by exactly one of them.
enum KeptNamingRow: CaseIterable, Sendable {
    /// Alice's unthreaded receipt at the event (`receipt.event_nid`).
    case receipt
    /// Alice's receipt in the thread rooted at the event, at another event (`receipt.thread_root_nid`).
    case receiptThread
    /// The account's desired own read marker at the event (`receipt_outbox.event_nid`).
    case ownMarker
    /// The account's desired own read marker in the thread rooted at the event, at another event
    /// (`receipt_outbox.thread_root_nid`).
    case ownMarkerThread
    /// The latest reply of a thread rooted at another event (`thread_summary.latest_nid`).
    case threadSummaryLatest
    /// The room's thread unread scope rooted at the event (`room_unread.root_nid`).
    case unreadRoot
    /// The room's fully-read marker at the event (`fully_read.event_nid`).
    case fullyRead

    /// The rows that can name an evicted event: eviction never evicts a thread's replies or summarised roots (they are
    /// held in place), so a thread summary names only events that stay.
    static let outsideThreads: [KeptNamingRow] = allCases.filter { $0 != .threadSummaryLatest }

    /// The rows an eviction keeps: a thread unread scope is not among them, because the eviction places no event, so the
    /// unread recount of its transaction (DC 11.4) finds no thread at the scope's root and drops the scope.
    static let keptThroughAnEviction: [KeptNamingRow] = outsideThreads.filter { $0 != .unreadRoot }

    /// The rows a forgotten room keeps once its history is gone: a thread unread scope is not among them, because the
    /// unread recount of the emptied timeline finds no thread and drops the scope.
    static let keptByAForgottenRoom: [KeptNamingRow] = allCases.filter { $0 != .unreadRoot }

    /// How the row is written: naming the event alone, or the event and a second one.
    var write: KeptNamingWrite {
        switch self {
        case .receipt: .single(.receipt)
        case .receiptThread: .paired(.receiptThread)
        case .ownMarker: .single(.ownMarker)
        case .ownMarkerThread: .paired(.ownMarkerThread)
        case .threadSummaryLatest: .paired(.threadSummaryLatest)
        case .unreadRoot: .single(.unreadRoot)
        case .fullyRead: .single(.fullyRead)
        }
    }
}

/// The statement that writes a `KeptNamingRow`, by how many events it names.
enum KeptNamingWrite {
    /// A row naming only the event.
    case single(TestSingleNamingWrite)
    /// A row naming the event and a second one.
    case paired(TestPairedNamingWrite)
}

/// Writes a kept row that names one event.
enum TestSingleNamingWrite: StoreStatement {
    /// Alice's unthreaded `m.read` receipt at the event.
    case receipt
    /// The account's desired own `m.read` marker at the event, at its main-sequence key.
    case ownMarker
    /// A thread unread scope rooted at the event.
    case unreadRoot
    /// The fully-read marker at the event.
    case fullyRead

    /// Room, event.
    typealias Bindings = Parameters<RoomNid, EventNid>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .receipt:
            """
            INSERT OR REPLACE INTO receipt (room_nid, user_nid, receipt_type, raw_type, thread, thread_root_nid, event_nid, receipt_ts,
                                            resolved_key, updated_commit)
            SELECT ?1, user_nid, 1, 'm.read', 1, -1, ?2, NULL, NULL, 0 FROM user_ref WHERE user_id = '@alice:example.org'
            """
        case .ownMarker:
            """
            INSERT OR REPLACE INTO receipt_outbox (room_nid, kind, thread, thread_root_nid, event_nid, desired_key, sent_key)
            SELECT ?1, 1, 1, -1, ?2, order_key, NULL FROM timeline_item WHERE event_nid = ?2
            """
        case .unreadRoot:
            """
            INSERT OR REPLACE INTO room_unread (room_nid, thread, root_nid, unread, notify, highlight, certainty, marked_unread)
            VALUES (?1, 3, ?2, 1, 0, 0, 0, 1)
            """
        case .fullyRead: "INSERT OR REPLACE INTO fully_read (room_nid, event_nid, resolved_key) VALUES (?1, ?2, NULL)"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a kept row that names two events, the named one in the column under test.
enum TestPairedNamingWrite: StoreStatement {
    /// Alice's `m.read` receipt in the thread rooted at the named event, at the second one.
    case receiptThread
    /// The account's desired own `m.read` marker in the thread rooted at the named event, at the second one's key.
    case ownMarkerThread
    /// A thread rooted at the second event whose latest reply is the named one.
    case threadSummaryLatest

    /// Room, named event, second event.
    typealias Bindings = Parameters<RoomNid, EventNid, EventNid>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .receiptThread:
            """
            INSERT OR REPLACE INTO receipt (room_nid, user_nid, receipt_type, raw_type, thread, thread_root_nid, event_nid, receipt_ts,
                                            resolved_key, updated_commit)
            SELECT ?1, user_nid, 1, 'm.read', 3, ?2, ?3, NULL, NULL, 0 FROM user_ref WHERE user_id = '@alice:example.org'
            """
        case .ownMarkerThread:
            """
            INSERT OR REPLACE INTO receipt_outbox (room_nid, kind, thread, thread_root_nid, event_nid, desired_key, sent_key)
            SELECT ?1, 1, 3, ?2, ?3, order_key, NULL FROM timeline_item WHERE event_nid = ?3
            """
        case .threadSummaryLatest:
            """
            INSERT OR REPLACE INTO thread_summary (root_nid, room_nid, reply_count, server_count, latest_nid, participated, activity_commit)
            VALUES (?3, ?1, 1, NULL, ?2, 1, 0)
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes `room_meta` and `room_encryption` directly.
enum TestRoomWrite: StoreStatement {
    /// The account left the room.
    case left
    /// The room is encrypted.
    case encrypted

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .left: "UPDATE room_meta SET own_membership = 4 WHERE room_nid = ?1"
        case .encrypted:
            """
            INSERT OR REPLACE INTO room_encryption (room_nid, state, confirmed_by, confirmed_commit, algorithm, settings_event_nid, downgrade,
                                                    rotation_period_ms, rotation_period_msgs)
            SELECT ?1, 2, 1, 0, 'm.megolm.v1.aes-sha2', event_nid, 1, NULL, NULL FROM event WHERE room_nid = ?1 AND type = 'm.room.create'
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts of one room's rows.
enum RoomCountProbe: StoreQuery {
    /// Non-state events.
    case messages
    /// State events.
    case stateEvents
    /// Timeline items in any sequence.
    case items
    /// Sequences.
    case sequences
    /// Search documents and pending rows of the room's events.
    case searchRows
    /// Raw bytes of the room's events.
    case eventBytes

    /// The room ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .messages:
            "SELECT count(*) FROM event WHERE state_key IS NULL AND room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)"
        case .stateEvents:
            "SELECT count(*) FROM event WHERE state_key IS NOT NULL AND room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)"
        case .items:
            """
            SELECT count(*) FROM timeline_item WHERE sequence_id IN (
              SELECT sequence_id FROM timeline_sequence WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1))
            """
        case .sequences: "SELECT count(*) FROM timeline_sequence WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)"
        case .searchRows:
            """
            SELECT (SELECT count(*) FROM search_doc WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1))
              + (SELECT count(*) FROM search_pending AS p JOIN event AS e ON e.event_nid = p.event_nid
                 WHERE e.room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1))
            """
        case .eventBytes:
            "SELECT coalesce(sum(raw_size), 0) FROM event WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
