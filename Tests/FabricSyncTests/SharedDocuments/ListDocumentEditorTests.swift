import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The ignore, image-pack and pinned-event edits through the production editor intent (`sync.sharedDocumentEdit`, DC
/// 13.2: read the latest copy, merge, `PUT`, read back): a document another device wrote with entries and members
/// Fabric does not know comes back from the server with all of them after each edit, and each edit is exactly one read,
/// one write and one read-back. The engine runs on a manual clock until it is quiescent, so every request has been
/// answered when the documents are read. Weaker oracle: the server is `MemoryDocumentServer`, which stores whole values
/// as a homeserver's account-data and state endpoints do.
@Suite(.scratchDirectory)
struct ListDocumentEditorTests {
    /// The room whose pins the tests edit.
    static let room = try! RoomId("!pins:example.org")
    /// The user the ignore edits add and remove.
    static let bob = try! UserId("@bob:example.org")

    /// Ignoring and then unignoring Bob keeps another user's entry, whose object has a member of its own, and the
    /// document's unknown top-level key, each time.
    @Test func ignoreEditsKeepAForeignEntryThroughTheEditor() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        let path = Self.path(GetAccountData(userId: DocumentHarness.me, type: "m.ignored_user_list"))
        harness.server.store(try Self.object(#"{"ignored_users":{"@carol:example.org":{"org.example.note":1}},"org.example.k":true}"#), at: path)

        // Act
        let added = try await Self.settle(try await harness.submit(.ignoredUsers(.add(Self.bob))), in: harness)
        let afterAdd = harness.server.document(at: path)
        let removed = try await Self.settle(try await harness.submit(.ignoredUsers(.remove(Self.bob))), in: harness)
        let afterRemove = harness.server.document(at: path)

        // Assert
        #expect(added == .succeeded)
        #expect(removed == .succeeded)
        #expect(afterAdd == (try Self.object(#"{"ignored_users":{"@carol:example.org":{"org.example.note":1},"@bob:example.org":{}},"org.example.k":true}"#)))
        #expect(afterRemove == (try Self.object(#"{"ignored_users":{"@carol:example.org":{"org.example.note":1}},"org.example.k":true}"#)))
        #expect(harness.server.requests == Array(repeating: ["GET \(path)", "PUT \(path)", "GET \(path)"], count: 2).flatMap(\.self))
    }

    /// Enabling another pack and then disabling it keeps the enabled pack's bottom-level object, which the schema asks
    /// clients to preserve (`m.image_pack.rooms.yaml`), and drops the room the disable emptied.
    @Test func imagePackEditsKeepAnOpaqueBottomObjectThroughTheEditor() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        let path = Self.path(GetAccountData(userId: DocumentHarness.me, type: "m.image_pack.rooms"))
        let seeded = try Self.object(#"{"rooms":{"!r:example.org":{"p":{"x":1}}}}"#)
        harness.server.store(seeded, at: path)
        let other = try RoomId("!other:example.org")

        // Act
        let enabled = try await Self.settle(try await harness.submit(.imagePackRooms(.enable(other, StateKey("q")))), in: harness)
        let afterEnable = harness.server.document(at: path)
        let disabled = try await Self.settle(try await harness.submit(.imagePackRooms(.disable(other, StateKey("q")))), in: harness)
        let afterDisable = harness.server.document(at: path)

        // Assert
        #expect(enabled == .succeeded)
        #expect(disabled == .succeeded)
        #expect(afterEnable == (try Self.object(#"{"rooms":{"!r:example.org":{"p":{"x":1}},"!other:example.org":{"q":{}}}}"#)))
        #expect(afterDisable == seeded)
    }

    /// A pin, a move and an unpin each write the expected order of the room's `m.room.pinned_events`, and the unknown
    /// key of the event's content survives all three.
    @Test func pinnedEditsKeepOrderThroughTheEditor() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        try await harness.join(Self.room, state: try RoomEvents.baseRoom(in: Self.room))
        let path = Self.path(GetRoomStateWithKey(roomId: Self.room, eventType: try EventType("m.room.pinned_events"), stateKey: StateKey("")))
        harness.server.store(try Self.object(#"{"pinned":["$1","$2"],"org.example.k":1}"#), at: path)

        // Act
        let pinned = try await Self.settle(try await harness.submit(.pinnedEvents(Self.room, .pin(try EventId("$3")))), in: harness)
        let afterPin = harness.server.document(at: path)
        let moved = try await Self.settle(
            try await harness.submit(.pinnedEvents(Self.room, .move(try EventId("$3"), .before(try EventId("$1"))))), in: harness)
        let afterMove = harness.server.document(at: path)
        let unpinned = try await Self.settle(try await harness.submit(.pinnedEvents(Self.room, .unpin(try EventId("$1")))), in: harness)
        let afterUnpin = harness.server.document(at: path)

        // Assert
        #expect(pinned == .succeeded)
        #expect(moved == .succeeded)
        #expect(unpinned == .succeeded)
        #expect(afterPin == (try Self.object(#"{"pinned":["$1","$2","$3"],"org.example.k":1}"#)))
        #expect(afterMove == (try Self.object(#"{"pinned":["$3","$1","$2"],"org.example.k":1}"#)))
        #expect(afterUnpin == (try Self.object(#"{"pinned":["$3","$2"],"org.example.k":1}"#)))
    }

    /// Runs an engine over the harness's store on a manual clock until it is quiescent and returns how `intent` ended;
    /// `nil` when it had not settled by then.
    static func settle(_ intent: IntentID, in harness: DocumentHarness) async throws -> IntentOutcome? {
        let time = ManualTimeSource()
        let engine = IntentEngine(
            writer: harness.writer, readers: harness.readers, feed: harness.feed, kinds: harness.kinds, conditions: AlwaysOnline(),
            time: time.timeSource, jitter: .none)
        let watch = await engine.watch(intent)
        _ = try await engine.runUntilQuiescent()
        let outcome = watch.settled
        await engine.stop()
        return outcome
    }

    /// The decoded request path of `endpoint`, as the memory server keys its documents.
    static func path<E: Endpoint>(_ endpoint: E) -> String {
        endpoint.target.removingPercentEncoding ?? endpoint.target
    }

    /// The object a JSON text encodes, member order as written.
    static func object(_ text: String) throws -> JSONObject {
        try JSONObject(json: JSONDocument.parse(Array(text.utf8)).root)
    }
}
