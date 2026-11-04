import FabricAPI
import FabricCore
import FabricJSON
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// DC 13.2's remote sub-steps for a room account-data document (`SharedDocumentKey.roomAccountData`) against
/// tuwunel: `fetchLatest` is one `GET /user/{u}/rooms/{r}/account_data/{type}` that reads a 404 as a confirmed
/// absence, and `put` is one `PUT` of the same path that tuwunel stores verbatim for that room only. No typed
/// edit names a room account-data document yet, so the test drives the editor the way its callers do (DC
/// 13.2, EI 1.28), and Alice's second device, a client of the same user under its own token, reads what landed in
/// plain HTTP.
@Suite(.scratchDirectory)
struct RoomAccountDataEditorTests {
    /// The editor reads a missing room document as absent, writes it with one request, reads it back as
    /// written, and touches neither the global document of the same type nor the same type in another room.
    @Test func roomAccountDataFetchAndPutRoundTripThroughTuwunel() async throws {
        try await DocumentFixture.with { fixture in
            // Arrange
            let room = try await fixture.createRoom("room-data")
            let other = try await fixture.createRoom("room-data-other")
            let type = try EventType("org.fabric.test.room_note")
            let key = SharedDocumentKey.roomAccountData(room, type)
            let editor = SharedDocumentEditor(account: fixture.alice, accountKey: fixture.net.account, sender: fixture.net.coordinator)
            let path = GetAccountDataPerRoom(userId: fixture.alice, roomId: room, type: type.rawValue).target
            let otherPath = GetAccountDataPerRoom(userId: fixture.alice, roomId: other, type: type.rawValue).target
            let content = try Self.object(["note": "fabric", "nested": ["kept": [1, 2]], "org.unknown.key": true])
            let foreign = try Self.object(["note": "second device"])
            try await fixture.secondDeviceWrite(foreign, at: otherPath)

            // Act
            let before = try await editor.fetchLatest(key, trace: TraceID.random())
            try await editor.put(.content(content), to: key, trace: TraceID.random())
            let after = try await editor.fetchLatest(key, trace: TraceID.random())
            let secondCopy = try await fixture.secondDeviceReadIfPresent(path)
            let globalCopy = try await fixture.secondDeviceReadIfPresent(fixture.accountDataPath(type.rawValue))
            let otherCopy = try await editor.fetchLatest(.roomAccountData(other, type), trace: TraceID.random())
            let gets = try await fixture.fabricRequests("GET", to: path)
            let puts = try await fixture.fabricRequests("PUT", to: path)

            // Assert
            #expect(before == .absent)
            #expect(try Self.canonical(after) == Self.canonical(content))
            #expect(try secondCopy.map { try Self.canonical($0) } == Self.canonical(content))
            #expect(globalCopy == nil)
            #expect(try Self.canonical(otherCopy) == Self.canonical(foreign))
            #expect(gets == 2)
            #expect(puts == 1)
        }
    }

    /// The canonical text of `document`'s object, so key order (which the server may change) never matters;
    /// an absent document has none.
    private static func canonical(_ document: LatestDocument) throws -> String? {
        switch document {
        case .absent: nil
        case .present(let object): try canonical(object)
        }
    }

    /// The canonical text of `object`.
    private static func canonical(_ object: JSONObject) throws -> String {
        String(decoding: try CanonicalJSON.encode(.object(object)), as: UTF8.self)
    }

    /// The object of `value`, through Fabric's parser as a server's body would be.
    private static func object(_ value: JSONValue) throws -> JSONObject {
        try JSONObject(json: try JSONDocument.parse(value.encoded()).root)
    }
}
