import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// The marked-unread flag's standing after `/sync` batches applied by the sync engine (DC 6.4 step 5d and 5e, 11.3,
/// 11.5): an own unthreaded receipt that clears the flag leaves the reset to publish, unless the same batch's
/// `m.marked_unread` document, stored after the room's receipts, already says `unread: false`. Weaker oracle: the
/// responses are scripted as a spec-following server sends them.
@Suite(.scratchDirectory)
struct MarkedUnreadSyncTests {
    /// The room.
    static let room = "!flag:example.org"
    /// The account.
    static let me = LocalEngine.me.rawValue
    /// The room's other member, who sent its message.
    static let alice = "@alice:example.org"

    /// A batch carrying an own receipt from another client and the server's `unread: false` leaves the flag the
    /// account's: opening the room afterwards queues no reset.
    @Test func batchWhoseServerDocumentFollowsTheOwnReceiptQueuesNoResetOnOpening() async throws {
        // Arrange
        let local = try await Self.syncedMarkedRoom(then: Self.response("s2", receipts: [Self.ownReceipt], unread: false))
        let markers = try await MarkerCommandsOverEngine.make(local)

        // Act
        try await markers.submitAndImport(SetMarkedUnreadCommand(room: try RoomId(Self.room), flag: .no))
        let intents = try await markers.markerIntents()

        // Assert
        #expect(intents.isEmpty)
    }

    /// A batch carrying only an own receipt from another client clears the flag locally while the server may still
    /// say `unread: true`: opening the room afterwards queues the reset.
    @Test func batchWithOnlyTheOwnReceiptQueuesTheResetOnOpening() async throws {
        // Arrange
        let local = try await Self.syncedMarkedRoom(then: Self.response("s2", receipts: [Self.ownReceipt], unread: nil))
        let markers = try await MarkerCommandsOverEngine.make(local)

        // Act
        try await markers.submitAndImport(SetMarkedUnreadCommand(room: try RoomId(Self.room), flag: .no))
        let intents = try await markers.markerIntents()

        // Assert
        #expect(intents == [.pending])
    }

    /// An engine that synced the room marked unread (`s1`) and then `second` (`s2`).
    private static func syncedMarkedRoom(then second: [UInt8]) async throws -> LocalEngine {
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.firstResponse()))
        local.server.answer(since: "s1", with: .body(Self.response("s1", receipts: [], unread: nil)))
        try await local.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s1" }
        local.server.answer(since: "s1", with: .body(second))
        local.server.answer(since: "s2", with: .body(Self.response("s2", receipts: [], unread: nil)))
        try await local.sync { snapshot throws(StoreFailure) in try CatchUpScript.position(snapshot) == "s2" }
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

/// The marker commands imported into a `LocalEngine`'s store as the owner imports them (`MarkerImport`), with the
/// publishing intents they queue left unsent.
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
            inbox: inbox, account: local.fixture.store.account, role: .app, signals: NoSignals(), localImports: ImportTrigger())
        return MarkerCommandsOverEngine(local: local, submitter: submitter, importer: CommandImporter(inbox: inbox, writer: local.writer, handlers: handlers))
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
