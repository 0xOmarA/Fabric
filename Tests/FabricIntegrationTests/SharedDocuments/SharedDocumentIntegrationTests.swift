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

/// `sync.sharedDocumentEdit` against tuwunel, with a nio-driven second device of the same user editing the
/// same documents and the fault proxy dropping or holding Fabric's responses (DC 13.2, C22, BB-A27).
@Suite(.scratchDirectory)
struct SharedDocumentIntegrationTests {

    /// C22: an `m.direct` edit keeps every entry it does not touch exactly as nio stored it, malformed ones
    /// included; an edit that must change a user's value that is not an array waits for the user without
    /// writing, and "replace this entry" then overwrites only that value.
    @Test func directPutPreservesMalformedEntryOrWaits() async throws {
        try await DocumentFixture.with(suite: "documents-malformed") { fixture in
            // Arrange
            let path = fixture.accountDataPath("m.direct")
            let malformed: JSONValue = [
                "@bob:example.org": "not an array", "@carol:example.org": ["!c:example.org", 42], "not a user id": ["!x:example.org"],
                "@erin:example.org": ["!e:example.org"],
            ]
            try await fixture.nioWrite(try JSONObject(json: try JSONDocument.parse(malformed.encoded()).root), at: path)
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
    /// Erin.
    static let erin = try! UserId("@erin:example.org")
}

extension DocumentFixture {
}

/// Edits and reads of documents as the tests write them.
extension JSONObject {
    /// The object with `rooms` under `user`.
    fileprivate func adding(_ rooms: JSONValue, at user: JSONKey) throws -> JSONObject {
        var copy = self
        copy[user] = rooms
        return copy
    }

    /// The object with `value` at `key` inside the object member `map`.
    fileprivate func setting(_ value: JSONValue, in map: JSONKey, at key: JSONKey) throws -> JSONObject {
        guard case .some(.object(var inner)) = self[map] else {
            throw IntegrationDocumentError.notAnObject(map.rawValue)
        }
        inner[key] = value
        var copy = self
        copy[map] = .object(inner)
        return copy
    }

    /// The object with `value` appended to the array member `list` (created when missing).
    fileprivate func appending(_ value: JSONValue, to list: JSONKey) throws -> JSONObject {
        let current: [JSONValue]
        switch self[list] {
        case .none: current = []
        case .some(.array(let values)): current = values
        case .some: throw IntegrationDocumentError.notAnArray(list.rawValue)
        }
        var copy = self
        copy[list] = .array(current + [value])
        return copy
    }

    /// The value at `key` inside the object member `map`.
    fileprivate func member(_ map: JSONKey, _ key: String) -> JSONValue? {
        guard case .some(.object(let inner)) = self[map] else {
            return nil
        }
        return inner[JSONKey(key)]
    }

    /// The `users` map of a power-levels document by user ID.
    fileprivate var users: [String: JSONValue] {
        guard case .some(.object(let map)) = self["users"] else {
            return [:]
        }
        return Dictionary(map.members.map { ($0.key.rawValue, $0.value) }, uniquingKeysWith: { _, last in last })
    }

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

/// Why a test's document edit could not be built.
private enum IntegrationDocumentError: Error {
    /// The member is not an object.
    case notAnObject(String)
    /// The member is not an array.
    case notAnArray(String)
}
