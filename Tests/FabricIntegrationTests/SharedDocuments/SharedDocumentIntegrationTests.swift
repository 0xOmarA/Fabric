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
    /// BB-A27 (attack R1-IC-07): the proxy drops the response of Fabric's write, the owner is killed before it
    /// retries, nio edits the document on top of what landed, and the next owner resumes from the store: it
    /// fetches the latest copy, finds its effect there and writes nothing, so nio's entry survives beside
    /// Fabric's. Run for `m.direct`, power levels and the server ACL.
    @Test func sharedDocumentRetryNeverClobbersForeignEdit() async throws {
        try await DocumentFixture.with(suite: "documents-a27") { fixture in
            // Arrange
            let room = try await fixture.createRoom("a27")
            let direct = LostResponseCase(
                path: fixture.accountDataPath("m.direct"), edit: .direct(.add(Users.bob, try RoomId("!b:example.org"))),
                foreign: { try $0.adding(["!d:example.org"], at: "@dave:example.org") })
            let power = LostResponseCase(
                path: try fixture.statePath(room, "m.room.power_levels"), edit: .powerLevels(room, .setUser(Users.bob, try PowerLevel(50)), .none),
                foreign: { try $0.setting(25, in: "users", at: "@carol:example.org") })
            let acl = LostResponseCase(
                path: try fixture.statePath(room, "m.room.server_acl"), edit: .serverACL(room, .add(.deny, try ACLPattern("evil.example"))),
                foreign: { try $0.appending("bad.example", to: "deny") })

            // Act
            let runs = [
                try await fixture.loseResponseThenEditElsewhere(direct), try await fixture.loseResponseThenEditElsewhere(power),
                try await fixture.loseResponseThenEditElsewhere(acl),
            ]

            // Assert
            #expect(runs.map(\.atKill.state) == [.pending, .pending, .pending])
            #expect(runs.map(\.atKill.step) == ["fetchLatest", "fetchLatest", "fetchLatest"])
            #expect(runs.map(\.outcome) == [.succeeded, .succeeded, .succeeded])
            #expect(runs.map(\.fabricPuts) == [1, 1, 1])
            #expect(runs[0].final["@bob:example.org"] == ["!b:example.org"])
            #expect(runs[0].final["@dave:example.org"] == ["!d:example.org"])
            #expect(runs[1].final.users == (runs[1].before?.users ?? [:]).merging(["@bob:example.org": 50, "@carol:example.org": 25]) { _, new in new })
            #expect(runs[2].final["deny"] == ["evil.example", "bad.example"])
            #expect(runs[2].final["allow"] == ["*"])
        }
    }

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

    /// C22, Law 16: `m.direct` edits by nio and by Fabric all survive. nio's edit before Fabric's read is kept
    /// because Fabric merges onto the latest copy, never its synced one; nio's whole-value write from a stale
    /// copy that lands between Fabric's write and its read-back erases Fabric's entry, and the read-back merges
    /// Fabric's patch again onto nio's document.
    @Test func concurrentDirectEditsAllSurvive() async throws {
        try await DocumentFixture.with(suite: "documents-direct") { fixture in
            // Arrange
            let path = fixture.accountDataPath("m.direct")
            try await fixture.seed(["@carol:example.org": ["!c:example.org"]], at: path)

            // Act
            let first = try await fixture.run(try await fixture.submit(.direct(.add(Users.bob, try RoomId("!b:example.org")))))
            let raced = try await fixture.raceStaleForeignWrite(
                path: path, edit: .direct(.add(Users.erin, try RoomId("!e:example.org"))),
                foreign: { try $0.adding(["!f:example.org"], at: "@frank:example.org") })

            // Assert
            #expect(first == .succeeded)
            #expect(raced.outcome == .succeeded)
            #expect(raced.overwritten["@erin:example.org"] == nil)
            #expect(raced.final["@carol:example.org"] == ["!c:example.org"])
            #expect(raced.final["@bob:example.org"] == ["!b:example.org"])
            #expect(raced.final["@frank:example.org"] == ["!f:example.org"])
            #expect(raced.final["@erin:example.org"] == ["!e:example.org"])
            #expect(raced.fabricPuts == 3)
        }
    }

    /// Two admins' power-level edits both persist: nio's edit before Fabric's read and nio's stale
    /// whole-value write between Fabric's write and its read-back both leave Fabric's level and nio's levels
    /// in the final event (DC 13.3).
    @Test func concurrentPowerLevelEditsBothPersist() async throws {
        try await DocumentFixture.with(suite: "documents-power") { fixture in
            // Arrange
            let room = try await fixture.createRoom("power")
            let path = try fixture.statePath(room, "m.room.power_levels")
            try await fixture.nioWrite(try await fixture.nioRead(path).setting(10, in: "users", at: "@dave:example.org"), at: path)

            // Act
            let raced = try await fixture.raceStaleForeignWrite(
                path: path, edit: .powerLevels(room, .setUser(Users.bob, try PowerLevel(50)), .none),
                foreign: { try $0.setting(25, in: "users", at: "@carol:example.org") })

            // Assert
            #expect(raced.outcome == .succeeded)
            #expect(raced.overwritten.member("users", "@bob:example.org") == nil)
            #expect(raced.before.users["@dave:example.org"] == 10)
            #expect(raced.final.users == raced.before.users.merging(["@bob:example.org": 50, "@carol:example.org": 25]) { _, new in new })
            #expect(raced.fabricPuts == 2)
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

/// One document of BB-A27: Fabric's edit and nio's change on top of what landed.
private struct LostResponseCase {
    /// The document's path.
    let path: String
    /// Fabric's edit.
    let edit: SharedDocumentEdit
    /// nio's change to the copy it reads.
    let foreign: @Sendable (JSONObject) throws -> JSONObject
}

/// What a lost-response run showed.
private struct LostResponseRun {
    /// The document before Fabric's edit, `nil` when there was none.
    let before: JSONObject?
    /// The intent's stored state, step and failure when the first owner was killed.
    let atKill: StoredIntentRow
    /// How the resumed intent ended.
    let outcome: IntentOutcome
    /// Fabric's writes of the document.
    let fabricPuts: Int
    /// The document at the end.
    let final: JSONObject
}

/// What a race with a stale foreign write showed.
private struct RaceRun {
    /// The document nio read before Fabric's write, which its stale write starts from.
    let before: JSONObject
    /// How Fabric's edit ended.
    let outcome: IntentOutcome
    /// The document right after nio's stale write.
    let overwritten: JSONObject
    /// The document at the end.
    let final: JSONObject
    /// Fabric's writes of the document over the whole test.
    let fabricPuts: Int
}

extension DocumentFixture {
    /// BB-A27's sequence for one document.
    fileprivate func loseResponseThenEditElsewhere(_ test: LostResponseCase) async throws -> LostResponseRun {
        let before = try await nioReadIfPresent(test.path)
        let rule = try await net.proxy.addRule(fabricPut(test.path), .dropAfterForward, times: 1)
        let intent = try await submit(test.edit)
        let first = startEngine(time: TestTimeSource().timeSource)
        let stored = try await eventuallyFinds("the dropped write is recorded") { () async throws -> StoredIntentRow? in
            guard let row = try await storedIntent(intent), row.lastFailure != nil else {
                return nil
            }
            return row
        }
        await first.stop()
        try await net.proxy.removeRule(rule)
        try await nioWrite(try test.foreign(try await nioRead(test.path)), at: test.path)
        let outcome = try await run(intent)
        return LostResponseRun(
            before: before, atKill: stored, outcome: outcome, fabricPuts: try await fabricRequests("PUT", to: test.path), final: try await serverDocument(test.path))
    }

    /// Holds the response of Fabric's write of `edit`, lets nio write `foreign` applied to the copy it read
    /// before that write, releases the response, and lets the edit finish.
    fileprivate func raceStaleForeignWrite(
        path: String, edit: SharedDocumentEdit, foreign: (JSONObject) throws -> JSONObject
    ) async throws -> RaceRun {
        let stale = try await nioRead(path)
        _ = try await net.proxy.addRule(fabricPut(path), .hold(name: "put", until: .release), times: 1)
        let intent = try await submit(edit)
        let running = startEngine()
        try await eventually("Fabric's write reached the server") { try await net.proxy.pending().holds.contains("put") }
        try await nioWrite(try foreign(stale), at: path)
        let overwritten = try await serverDocument(path)
        try await net.proxy.release(name: "put")
        let outcome = await running.engine.handle(for: intent).outcome()
        await running.stop()
        return RaceRun(before: stale, outcome: outcome, overwritten: overwritten, final: try await serverDocument(path), fabricPuts: try await fabricRequests("PUT", to: path))
    }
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
