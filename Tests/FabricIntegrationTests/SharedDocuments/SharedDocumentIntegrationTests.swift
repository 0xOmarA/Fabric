import FabricAPI
import FabricCore
import FabricJSON
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// `sync.sharedDocumentEdit` against tuwunel, with a second device of the same user writing the same document in
/// plain HTTP (DC 13.2, C22): what tuwunel stores verbatim, malformed entries included, is what Fabric's merge keeps.
/// The races with another device (a lost response, a stale whole-value write) are FabricSyncTests'
/// `SharedDocumentRaceTests`, on a scripted server.
@Suite(.scratchDirectory)
struct SharedDocumentIntegrationTests {
    /// C22: an `m.direct` edit keeps every entry it does not touch exactly as the second device stored it, malformed ones
    /// included; an edit that must change a user's value that is not an array waits for the user without
    /// writing, and "replace this entry" then overwrites only that value.
    @Test func directPutPreservesMalformedEntryOrWaits() async throws {
        try await DocumentFixture.with { fixture in
            // Arrange
            let path = fixture.accountDataPath("m.direct")
            let malformed: JSONValue = [
                "@bob:example.org": "not an array", "@carol:example.org": ["!c:example.org", 42], "not a user id": ["!x:example.org"],
                "@erin:example.org": ["!e:example.org"],
            ]
            try await fixture.secondDeviceWrite(try JSONObject(json: try JSONDocument.parse(malformed.encoded()).root), at: path)
            let untouched = try await fixture.serverDocument(path)

            // Act
            let added = try await fixture.run(try await fixture.submit(.direct(.add(Users.dave, try RoomId("!d:example.org")))))
            let afterAdd = try await fixture.serverDocument(path)
            let blocked = try await fixture.submit(.direct(.add(Users.bob, try RoomId("!b:example.org"))))
            let parked = try await fixture.run(blocked)
            let whileParked = try await fixture.serverDocument(path)
            let putsWhileParked = try await fixture.fabricRequests("PUT", to: path)
            try await fixture.replaceUndecodableEntry(of: blocked)
            let replaced = try await fixture.run(blocked)
            let afterReplace = try await fixture.serverDocument(path)

            // Assert
            #expect(added == .succeeded)
            #expect(afterAdd.removing("@dave:example.org").isSameDocument(as: untouched))
            #expect(afterAdd["@dave:example.org"] == ["!d:example.org"])
            #expect(parked == .parked(.documentNeedsAttention(.globalAccountData(try EventType("m.direct")))))
            #expect(whileParked.isSameDocument(as: afterAdd))
            #expect(putsWhileParked == 1)
            #expect(replaced == .succeeded)
            #expect(afterReplace["@bob:example.org"] == ["!b:example.org"])
            #expect(afterReplace.removing("@bob:example.org").isSameDocument(as: afterAdd.removing("@bob:example.org")))
        }
    }
}

/// Users the documents name.
private enum Users {
    /// Bob.
    static let bob = try! UserId("@bob:example.org")
    /// Dave.
    static let dave = try! UserId("@dave:example.org")
}

/// Edits and reads of documents as the tests write them.
extension JSONObject {
    /// The object without `key`.
    fileprivate func removing(_ key: JSONKey) -> JSONObject {
        var copy = self
        copy[key] = nil
        return copy
    }

    /// Whether both objects have the same members whatever their order.
    fileprivate func isSameDocument(as other: JSONObject) -> Bool {
        Set(keys) == Set(other.keys) && keys.allSatisfy { self[$0] == other[$0] }
    }
}
