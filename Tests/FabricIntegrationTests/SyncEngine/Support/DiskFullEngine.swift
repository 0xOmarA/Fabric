import FabricAPI
import FabricCore
import FabricE2EE
import FabricRichText
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// One sync engine over a fresh account store whose folder is a test-VFS world, answering its `/sync` from a
/// `MemoryHomeserver` script, every clock of the engine the store's own `ManualTimeSource`: the unit of the disk-full
/// matrix of `DiskFullEncryptionTests` (docs/TESTING.md "Crash injection": disk full is a TestVFS fault by I/O ordinal).
///
/// The script is the initial sync of an account that joined one encrypted room, cut by a small segment budget into
/// state parts of three events, so the response commits as several units. The state emitter puts the room's non-member
/// events first (create, power levels, join rules, encryption), three per part: the first part commits the room with
/// its create and no encryption, the second the encryption alone, so a full disk at a write of the second part leaves
/// the room stored and its encryption not. Bob's member follows in a part of its own, then the final part with the
/// account's own member and the timeline. The request from the response's `next_batch` parks: a run ends there. The
/// writer checkpoints only when asked, so the world's counted calls during a run are the engine's commits alone.
///
/// ```swift
/// let engine = try await DiskFullEngine.make()
/// engine.world.arm([SQLiteFaultRule(at: ordinal, .fullUntilReleased)])
/// let run = engine.start()
/// let first = await run.settled()
/// ```
struct DiskFullEngine: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// The room's creator.
    static let bob = try! UserId("@bob:example.org")
    /// The encrypted room.
    static let room = try! RoomId("!secret:example.org")
    /// The account.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The position after the initial sync; its request parks.
    static let parkedSince = "s1"
    /// The budget: state parts of three events, room segments of two events. With the script's four non-member events
    /// it puts the encryption in a part after the room's create.
    static let budget = try! SegmentBudget(
        toDeviceEvents: 100, rooms: 1, events: 2, bytes: 128 * 1_024, partEvents: 3, partBytes: 512 * 1_024, receiptGroup: 500)

    /// The world over the store's folder.
    let world: SQLiteTestWorld
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The script's server, on a clock of its own that nothing advances.
    let server: MemoryHomeserver
    /// The engine's parts.
    let parts: SyncEngineParts
    /// What the engine reported.
    let observer: RecordingSyncObserver
    /// Every clock of the engine.
    let time: ManualTimeSource

    /// A fresh store from the process's template under a new world, acquired, with the engine's parts over it.
    static func make() async throws -> DiskFullEngine {
        let root = try TestScratch.newFolder(named: "disk-full")
        let world = try TestStorage.world(at: root)
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [BindingStandInModule.self, E2EEModule.self])
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext()),
            RoomSummary(ownUser: me, plaintext: DecryptedRelationPlaintext(), previewWords: words),
            UnreadCounts(account: me, plaintext: DecryptedRelationPlaintext()), RoomListOrder(), SpaceGraph(),
        ]
        let keys = PosterKeys()
        let writer = try FencedWriter(
            store: store, lease: lease, registry: try ProjectionRegistry(projections), sealing: keys, feed: ChangeFeed(), checkpoints: .manual)
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: ManualTimeSource())
        server.addRoute(script)
        let sender = server.sender(time: time.timeSource)
        let own = OwnDevice(user: me, device: try DeviceId("DISKFULL"), account: account)
        var kinds = IntentKindRegistry()
        let steps = StateSnapshotSteps(sender: sender, account: account, readers: readers, paths: store.paths, ingest: RoomStateIngest(account: me))
        try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
        try kinds.register(RefreshRoomStateKind(steps: steps))
        try kinds.register(ResolveSendersKind(sender: sender, account: account))
        try kinds.register(VerifyOwnMembershipKind(sender: sender, account: account, user: me, kinds: kinds))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        let editor = SharedDocumentEditor(account: me, accountKey: account, sender: sender)
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        let sources = DecryptionSources(
            events: StoredEncryptedEvents(), membership: VisibleMembershipAtEvent(), relevance: NotifyingRelevance(), backup: NoKeyBackup())
        let homeserver = PipelineHomeserverClock()
        let observer = RecordingSyncObserver()
        let parts = SyncEngineParts(
            store: store, writer: writer, readers: readers, sender: sender, bytes: NoResponseBytes(),
            crypto: CryptoIngest(device: own, creator: IntentCreator(kinds: kinds), sources: sources),
            verification: VerificationService(
                device: own, creator: IntentCreator(kinds: kinds), clock: homeserver, room: UnavailableRoomTransport(),
                release: BlockedSendRelease(
                    context: EncryptionContext(
                        device: own, facts: DataCoreRoomFacts(account: me), policy: FixedSharingPolicy(.crossSignedOrIdentityless),
                        homeserverClock: homeserver, time: time.timeSource),
                    kinds: kinds)),
            kinds: kinds, user: me, role: .app, time: time.timeSource, observer: observer, jitter: .none, budget: budget)
        return DiskFullEngine(world: world, writer: writer, readers: readers, server: server, parts: parts, observer: observer, time: time)
    }

    /// Starts the engine from the stored position as a tracked task of the store's clock.
    func start() -> DiskFullRun {
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: parts, stop: stop)
        let task = time.activity.root("sync.engine") { () async -> Result<SyncStopReason, SyncEngineFailure> in
            do throws(SyncEngineFailure) {
                return .success(try await engine.run())
            } catch {
                return .failure(error)
            }
        }
        return DiskFullRun(stop: stop, task: task, server: server, time: time)
    }

    /// The room's encryption as EI's send decision reads it (`RoomFactsSource` over DC's sticky tri-state).
    func encryption() async throws -> RoomEncryptionFact {
        try await readers.read { snapshot throws(StoreFailure) in try DataCoreRoomFacts(account: Self.me).encryption(of: Self.room, in: snapshot) }.value
    }

    /// Whether the store holds the room (its `room_meta` row, written with its first part): an `unknown` encryption
    /// of a stored room is the state a full disk between the room's create and its encryption leaves.
    func room() async throws -> DiskFullRoom {
        try await readers.read { snapshot throws(StoreFailure) -> DiskFullRoom in
            guard case .interned(let nid) = try snapshot.lookup(Self.room), case .known = try RoomMetaStore.presence(of: nid, in: snapshot) else {
                return .unseen
            }
            return .stored
        }.value
    }

    /// Releases ownership.
    func release() async {
        await writer.release()
    }

    /// Answers the initial sync with the room's join and parks every request from `parkedSince`.
    private static let script = MemoryRoute("disk-full-script", serving: .sync) { request, _ in
        guard request.queryValue("since") == nil else {
            return .park
        }
        return .answer(.response(ServerResponse(status: 200, body: .bytes(initialSync, contentType: "application/json"))))
    }

    /// The initial sync: the room's create, power levels, join rules and encryption, the joins of bob and the account, and
    /// two messages in the timeline. It commits as the parts [create, power levels, join rules], [encryption], [bob's
    /// member], then the final part with the account's own member and the timeline: the join rules are what move the
    /// encryption out of the create's part.
    static let initialSync: [UInt8] = {
        let members = [bob.rawValue, me.rawValue]
        var state = [
            event("$create", type: "m.room.create", key: "", sender: bob.rawValue, content: #"{"room_version":"11"}"#),
            event("$power", type: "m.room.power_levels", key: "", sender: bob.rawValue, content: #"{"users":{"\#(bob.rawValue)":100}}"#),
            event("$joinRules", type: "m.room.join_rules", key: "", sender: bob.rawValue, content: #"{"join_rule":"invite"}"#),
            event("$encryption", type: "m.room.encryption", key: "", sender: bob.rawValue, content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#),
        ]
        state += members.enumerated().map { index, user in
            event("$join\(index)", type: "m.room.member", key: user, sender: user, content: #"{"membership":"join"}"#)
        }
        let timeline = (1...2).map { index in
            #"{"event_id":"$message\#(index)","type":"m.room.message","sender":"\#(bob.rawValue)","origin_server_ts":\#(2_000 + index),"content":{"msgtype":"m.text","body":"message \#(index)"}}"#
        }
        let joined =
            #""\#(room.rawValue)":{"summary":{"m.joined_member_count":\#(members.count),"m.invited_member_count":0},"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(timeline.joined(separator: ","))],"limited":false,"prev_batch":"p0"}}"#
        return Array(
            #"{"next_batch":"\#(parkedSince)","to_device":{"events":[]},"account_data":{"events":[]},"rooms":{"join":{\#(joined)}}}"#.utf8)
    }()

    /// A state event at a fixed server time.
    private static func event(_ id: String, type: String, key: String, sender: String, content: String) -> String {
        #"{"event_id":"\#(id)","type":"\#(type)","state_key":"\#(key)","sender":"\#(sender)","origin_server_ts":1000,"content":\#(content)}"#
    }
}

/// An engine of a `DiskFullEngine` running.
struct DiskFullRun: Sendable {
    /// The engine's stop switch.
    let stop: SyncStopSwitch
    /// Its task.
    let task: Task<Result<SyncStopReason, SyncEngineFailure>, Never>
    /// The script's server.
    let server: MemoryHomeserver
    /// The engine's clocks.
    let time: ManualTimeSource

    /// Settles the engine (it waits on its clock, on the server or has ended) and says which: `parked` once its request
    /// from `parkedSince` arrived, `sleeping` while it waits out a backoff, `stalled` otherwise.
    func settled() async -> DiskFullStep {
        await time.settle()
        if server.exchanges(matching: .sync).contains(where: { $0.request.queryValue("since") == DiskFullEngine.parkedSince }) {
            return .parked
        }
        return time.sleeperCount > 0 ? .sleeping : .stalled
    }

    /// Ends the engine's backoff by advancing its clocks exactly to the deadline, then settles it as `settled()` does;
    /// `stalled` when nothing slept.
    func wakeUntilSettled() async -> DiskFullStep {
        guard let next = time.nextDeadline else {
            return .stalled
        }
        await time.advance(by: next.after)
        return await settled()
    }

    /// Requests the terminating stop and returns how the engine ended.
    func stopped() async -> Result<SyncStopReason, SyncEngineFailure> {
        stop.request(.terminating)
        return await task.value
    }
}

/// Whether a `DiskFullEngine`'s store holds the room.
enum DiskFullRoom: Sendable, Equatable {
    /// No row: none of the room's parts has committed.
    case unseen
    /// The room's row exists: at least its first part committed.
    case stored
}

/// Where a settled `DiskFullRun` stands.
enum DiskFullStep: Sendable, Equatable {
    /// The engine waits on its clock.
    case sleeping
    /// Its request from the script's `next_batch` arrived: the whole response is applied.
    case parked
    /// Neither: it ended, or waits on something else.
    case stalled
}
