import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// `sync.sharedDocumentEdit` from import to the server (DC 13.2): typed precondition failures, writes that
/// land without a resend, and the pending echo the UI reads (C50).
@Suite(.scratchDirectory)
struct SharedDocumentEditTests {
    /// The room the topic tests edit.
    static let room = try! RoomId("!room:example.org")

    /// A room-tag edit naming a tag over the spec's 255 bytes (`tags.md`) is refused when the edit is keyed, before any
    /// command carries it, so no request can write it; adding and removing a tag of exactly 255 bytes is keyed on the
    /// room's tags document.
    @Test func roomTagEditsOverTheByteLimitAreRefusedBeforeWriting() throws {
        // Arrange
        let longest = TagName.unknown("u." + String(repeating: "w", count: 253))
        let over = TagName.unknown("u." + String(repeating: "w", count: 254))

        // Act
        let added = try KeyedDocumentEdit(.roomTags(Self.room, .add(longest, nil)))
        let removed = try KeyedDocumentEdit(.roomTags(Self.room, .remove(longest)))
        let refusedAdd = #expect(throws: IdentifierError.self) { try KeyedDocumentEdit(.roomTags(Self.room, .add(over, nil))) }
        let refusedRemove = #expect(throws: IdentifierError.self) { try KeyedDocumentEdit(.roomTags(Self.room, .remove(over))) }

        // Assert
        #expect(added.key == .roomTags(Self.room))
        #expect(removed.key == .roomTags(Self.room))
        #expect(refusedAdd == .tooLong(bytes: 256, limit: 255))
        #expect(refusedRemove == .tooLong(bytes: 256, limit: 255))
    }

    /// A compare-and-set switch of the default key whose expected key is no longer the default ends the edit
    /// with the typed `preconditionFailed`, never a park, without any write: the server keeps the other
    /// device's default, the merge hands the latest copy to the calling kind, and the echo is gone (DC 13.2,
    /// 13.3; EI 1.28).
    @Test func compareAndSetDefaultKeyFailsTypedNotParked() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        let path = Self.path(GetAccountData(userId: DocumentHarness.me, type: "m.secret_storage.default_key"))
        let elsewhere = JSONObject(members: [JSONObject.Member(key: "key", value: "elsewhere")])
        harness.server.store(elsewhere, at: path)
        let edit = SharedDocumentEdit.defaultKey(.compareAndSwitch(expected: .key(try SecretStorageKeyID("old")), to: try SecretStorageKeyID("new")))
        let intent = try await harness.submit(edit)

        // Act
        let outcome = try await harness.run(intent)
        let merged = SharedDocumentMerge.merge(try KeyedDocumentEdit(edit), onto: .present(elsewhere), policy: .waitForUser)

        // Assert
        #expect(outcome == .failed(.preconditionFailed))
        #expect(merged == .preconditionFailed(.present(elsewhere)))
        #expect(harness.server.requests == ["GET \(path)"])
        #expect(harness.server.document(at: path) == elsewhere)
        #expect(try await harness.echoRows() == 0)
    }

    /// A compare-and-set switch whose target is already the default (an earlier attempt whose response was
    /// lost) succeeds after one read, without writing again (DC 13.3).
    @Test func compareAndSetDefaultKeyAlreadySwitchedSucceedsWithoutWrite() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        let path = Self.path(GetAccountData(userId: DocumentHarness.me, type: "m.secret_storage.default_key"))
        harness.server.store(JSONObject(members: [JSONObject.Member(key: "key", value: "new")]), at: path)
        let intent = try await harness.submit(
            .defaultKey(.compareAndSwitch(expected: .key(try SecretStorageKeyID("old")), to: try SecretStorageKeyID("new"))))

        // Act
        let outcome = try await harness.run(intent)

        // Assert
        #expect(outcome == .succeeded)
        #expect(harness.server.requests == ["GET \(path)"])
    }

    /// A topic edit shows at once through the pending echo, a sync delivering an older topic meanwhile does
    /// not replace it on screen, and once the write is read back the echo is gone and the synced value shows
    /// again (C50, DC 13.2).
    @Test func topicEditShowsPendingValue() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        try await harness.join(Self.room, state: try RoomEvents.baseRoom(in: Self.room))
        let path = Self.path(GetRoomStateWithKey(roomId: Self.room, eventType: try EventType("m.room.topic"), stateKey: StateKey("")))
        harness.server.store(JSONObject(members: [JSONObject.Member(key: "topic", value: "First")]), at: path)
        let before = try await harness.shownTopic(of: Self.room)

        // Act
        let intent = try await harness.submit(.topic(Self.room, .set("Second")))
        let pending = try await harness.shownTopic(of: Self.room)
        try await harness.sync(Self.room, state: [try RoomEvents.state("m.room.topic", "", #"{"topic":"Older"}"#, id: "$older", in: Self.room)])
        let afterOlderSync = try await harness.shownTopic(of: Self.room)
        let outcome = try await harness.run(intent)
        let settled = try await harness.shownTopic(of: Self.room)

        // Assert
        #expect(before == "First")
        #expect(pending == "Second")
        #expect(afterOlderSync == "Second")
        #expect(outcome == .succeeded)
        #expect(settled == "Older")
        #expect(harness.server.document(at: path)?["topic"] == "Second")
        #expect(harness.server.requests == ["GET \(path)", "PUT \(path)", "GET \(path)"])
        #expect(try await harness.echoRows() == 0)
    }

    /// The decoded request path of `endpoint`, as the memory server keys its documents.
    static func path<E: Endpoint>(_ endpoint: E) -> String {
        endpoint.target.removingPercentEncoding ?? endpoint.target
    }
}
