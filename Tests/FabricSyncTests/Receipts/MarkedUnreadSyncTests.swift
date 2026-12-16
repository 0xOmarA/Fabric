import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Testing

/// The marked-unread flag's standing after `/sync` batches applied by the sync engine (DC 6.4 step 5d and 5e, 11.3,
/// 11.5): an own unthreaded receipt that clears the flag leaves the reset to publish, unless the same batch's
/// `m.marked_unread` document, stored after the room's receipts, already says `unread: false`. Weaker oracle: the
/// responses are scripted as a spec-following server sends them.
///
/// The engine runs on `LocalEngine`'s manual clocks until its request from `s2` parks at the end of the script
/// (`LocalEngine.apply(through:)`), so both batches are applied, in their own commits, when the test reads the store:
/// no polling, no deadline.
@Suite(.scratchDirectory)
struct MarkedUnreadSyncTests {
    /// The room.
    static let room = "!flag:example.org"
    /// The account.
    static let me = LocalEngine.me.rawValue
    /// The room's other member, who sent its message.
    static let alice = "@alice:example.org"

    /// A synced batch carrying an own receipt from another client and, after it, the server's `unread: false` leaves
    /// the flag the account's: opening the room afterwards queues no reset and leaves the room unmarked.
    @Test func syncedBatchWhoseServerDocumentFollowsTheOwnReceiptQueuesNoResetOnOpening() async throws {
        // Arrange
        let local = try await Self.syncedMarkedRoom(then: Self.response("s2", receipts: [Self.ownReceipt], unread: false))
        let markers = try await MarkerCommandsOverEngine.make(local)

        // Act
        try await markers.submitAndImport(SetMarkedUnreadCommand(room: try RoomId(Self.room), flag: .no))
        let intents = try await markers.markerIntents()
        let requests = local.server.requests.map(\.since?.rawValue)

        // Assert
        #expect(requests == [nil, "s1", "s2"])
        #expect(intents.isEmpty)
    }

    /// A synced batch carrying only an own receipt from another client clears the flag locally while the server may
    /// still say `unread: true`: opening the room afterwards queues exactly one pending reset.
    @Test func syncedBatchWithOnlyTheOwnReceiptQueuesTheResetOnOpening() async throws {
        // Arrange
        let local = try await Self.syncedMarkedRoom(then: Self.response("s2", receipts: [Self.ownReceipt], unread: nil))
        let markers = try await MarkerCommandsOverEngine.make(local)

        // Act
        try await markers.submitAndImport(SetMarkedUnreadCommand(room: try RoomId(Self.room), flag: .no))
        let intents = try await markers.markerIntents()
        let requests = local.server.requests.map(\.since?.rawValue)

        // Assert
        #expect(requests == [nil, "s1", "s2"])
        #expect(intents == [.pending])
    }

    /// The user marks the room read while the server still sends its older `unread: true` (the echo of an earlier
    /// publication): the batch that carries it lands while the command's publishing intent is live, so the local flag
    /// stays the command's `no` (the value that intent's `prepare` freezes) and the intent stays pending.
    @Test func serverDocumentSyncedWhileTheCommandsFlagIsBeingPublishedLeavesTheCommandsFlag() async throws {
        // Arrange
        let room = try RoomId(Self.room)
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.firstResponse()))
        try await local.apply(through: "s1")
        let markers = try await MarkerCommandsOverEngine.make(local)
        try await markers.submitAndImport(SetMarkedUnreadCommand(room: room, flag: .no))
        local.server.answer(since: "s1", with: .body(Self.response("s2", receipts: [], unread: true)))

        // Act
        try await local.apply(through: "s2")
        let flag = try await local.read { snapshot throws(StoreFailure) in try Self.flag(of: room, in: snapshot) }
        let intents = try await markers.markerIntents()

        // Assert
        #expect(flag == .no)
        #expect(intents == [.pending])
    }

    /// `room`'s marked-unread flag as the counts read it; `nil` while the room is not counted.
    private static func flag(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MarkedUnread? {
        switch try UnreadRead.counts(of: room, account: LocalEngine.me, in: snapshot) {
        case .counted(let counts): counts.markedUnread
        case .notCounted: nil
        }
    }

    /// An engine that synced the room marked unread (`s1`) and then `second` (`s2`), stopped where its request from
    /// `s2` parked at the end of the script.
    private static func syncedMarkedRoom(then second: [UInt8]) async throws -> LocalEngine {
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.firstResponse()))
        local.server.answer(since: "s1", with: .body(second))
        try await local.apply(through: "s2")
        return local
    }

    /// The initial response: the room joined with alice's message and the server's `unread: true`.
    private static func firstResponse() -> [UInt8] {
        let state =
            SyntheticSync.baseState(room: room, creator: me, encrypted: false) + [
                SyntheticSync.ownJoin(of: room, user: me),
                SyntheticSync.state("$alice_join", type: "m.room.member", key: alice, sender: alice, content: #"{"membership":"join"}"#),
            ]
        let member =
            #""\#(room)":{"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[\#(SyntheticSync.message("$m1", sender: alice, body: "hi"))],"limited":false,"prev_batch":"p0"},"account_data":{"events":[\#(markedUnread(true))]}}"#
        return SyntheticSync.response(nextBatch: "s1", joined: [member])
    }

    /// A later response for the room with `receipts` and, unless `nil`, the server's `m.marked_unread` document.
    private static func response(_ next: String, receipts: [String], unread: Bool?) -> [UInt8] {
        let accountData = unread.map { [markedUnread($0)] } ?? []
        let member =
            #""\#(room)":{"timeline":{"events":[],"limited":false,"prev_batch":"p_\#(next)"},"ephemeral":{"events":[\#(receipts.joined(separator: ","))]},"account_data":{"events":[\#(accountData.joined(separator: ","))]}}"#
        return SyntheticSync.response(nextBatch: next, joined: [member])
    }

    /// The account's own unthreaded `m.read` receipt at `$m1`, as another of its clients sent it.
    static let ownReceipt = #"{"type":"m.receipt","content":{"$m1":{"m.read":{"\#(me)":{"ts":1700000000000}}}}}"#

    /// The `m.marked_unread` event saying `unread`.
    private static func markedUnread(_ unread: Bool) -> String {
        #"{"type":"m.marked_unread","content":{"unread":\#(unread)}}"#
    }
}

/// The marker commands imported into a `LocalEngine`'s store as the owner imports them (`MarkerImport`), on the
/// engine's manual clocks, with the publishing intents they queue left unsent: the tests read what the import queued,
/// not what an intent engine later sends.
struct MarkerCommandsOverEngine {
    /// The engine whose store takes the commands.
    let local: LocalEngine
    /// Submits commands as the app does.
    let submitter: InboxCommandSubmitter
    /// Imports them as the owner does.
    let importer: CommandImporter

    /// The commands over `local`'s store.
    static func make(_ local: LocalEngine) async throws -> MarkerCommandsOverEngine {
        var kinds = IntentKindRegistry()
        try kinds.register(PublishMarkerKind(account: LocalEngine.me, accountKey: local.fixture.store.account, sender: ScriptedMarkerServer()))
        var handlers = CommandHandlerRegistry()
        try MarkerImport(account: LocalEngine.me, kinds: kinds).register(into: &handlers)
        let inbox = try await InboxWriter.open(local.fixture.store.paths, profile: ConnectionProfile(.app), sealing: local.fixture.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: local.fixture.store.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let importer = CommandImporter(inbox: inbox, writer: local.writer, handlers: handlers, time: local.time.timeSource)
        return MarkerCommandsOverEngine(local: local, submitter: submitter, importer: importer)
    }

    /// Submits a command and imports it.
    func submitAndImport<Payload: CommandPayload>(_ payload: Payload) async throws {
        _ = try await submitter.submit(try Command(payload, lane: .independent, origin: .ui))
        _ = try await importer.importPending()
    }

    /// Every `sync.publishMarker` intent, with its state.
    func markerIntents() async throws -> [IntentState] {
        try await local.read { snapshot throws(StoreFailure) in try snapshot.query(MarkerIntentsProbe.all, NoBindings()).map(\.state) }
    }
}
