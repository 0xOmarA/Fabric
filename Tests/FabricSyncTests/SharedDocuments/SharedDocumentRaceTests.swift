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

/// `sync.sharedDocumentEdit` racing another device of the same user on a scripted server and a manual clock (DC 13.2,
/// 13.3, C22, Law 16, BB-A27): a write whose response was lost is never replayed over an edit another device made on
/// top of it, and another device's stale whole-value write between Fabric's write and its read-back is merged over
/// again. Both faults happen inside the request (`MemoryDocumentServer`), so nothing waits for them, and every engine
/// runs until it has nothing left to do.
@Suite(.scratchDirectory)
struct SharedDocumentRaceTests {
    /// The room whose state documents the tests edit.
    static let room = try! RoomId("!race:example.org")
    /// The user the edits are about.
    static let bob = try! UserId("@bob:example.org")
    /// The account's own server, which an ACL edit must keep allowed.
    static let ownServer = try! ServerName("example.org")

    /// BB-A27 (attack R1-IC-07), for `m.direct`, power levels and the server ACL: Fabric's write lands and its response
    /// is lost, the owner is killed while the edit waits to retry, another device edits the document on top of what
    /// landed, and the next owner resumes from the store alone. The killed owner left the edit pending at `fetchLatest`
    /// with the unknown outcome recorded; the next owner reads the latest copy, finds its own effect there and writes
    /// nothing, so the document ends as Fabric's write plus the other device's edit, exactly, after one `PUT`.
    @Test(arguments: LostWriteCase.allCases)
    func documentRetryMergesTheForeignEditExactlyOnce(_ document: LostWriteCase) async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        let path = try document.path
        if let seed = document.seed {
            harness.server.store(seed, at: path)
        }
        harness.server.loseResponses(ofPutsAt: path, count: 1)
        let intent = try await harness.submit(try document.edit)

        // Act
        let killed = try await harness.launch(watching: intent)
        let atKill = try await harness.header(of: intent)
        let failureAtKill = try await harness.lastFailure(of: intent)
        await killed.stop()
        let landed = try #require(harness.server.document(at: path))
        harness.server.store(try document.foreign(landed), at: path)
        let resumed = try await harness.launch(watching: intent)
        let outcome = resumed.outcome
        await resumed.stop()

        // Assert
        let expected = try document.expected
        guard case .found(let row) = atKill else {
            Issue.record("the edit's row was gone when the owner was killed")
            return
        }
        #expect(row.state == .pending)
        #expect(row.step == "fetchLatest")
        #expect(failureAtKill != nil)
        #expect(outcome == .succeeded)
        #expect(harness.server.requests == ["GET \(path)", "PUT \(path)", "GET \(path)"])
        #expect(harness.server.document(at: path).map { $0.isSameDocument(as: expected) } == true)
        #expect(try await harness.echoRows() == 0)
    }

    /// C22, Law 16: an `m.direct` edit made after another device's edit keeps it, because Fabric merges onto the latest
    /// copy; the other device's whole-value write from a copy it read before Fabric's write lands between that write and
    /// its read-back and erases Fabric's entry, and the read-back merges Fabric's patch again onto the other device's
    /// document. Every entry survives, after exactly three `PUT`s: one for the first edit, two for the raced one.
    @Test func directEditErasedByAStaleWholeValueWriteIsMergedBackAfterItsReadBack() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        let path = SharedDocumentEditTests.path(GetAccountData(userId: DocumentHarness.me, type: "m.direct"))
        harness.server.store(["@carol:example.org": ["!c:example.org"]], at: path)
        let first = try await harness.submit(.direct(.add(Self.bob, try RoomId("!b:example.org"))))
        let firstOutcome = try await harness.run(first)
        var stale = try #require(harness.server.document(at: path))
        stale["@frank:example.org"] = ["!f:example.org"]
        harness.server.overwriteAfterNextPut(at: path, with: stale)
        let raced = try await harness.submit(.direct(.add(try UserId("@erin:example.org"), try RoomId("!e:example.org"))))

        // Act
        let outcome = try await harness.run(raced)

        // Assert
        let expected: JSONObject = [
            "@carol:example.org": ["!c:example.org"], "@bob:example.org": ["!b:example.org"], "@frank:example.org": ["!f:example.org"],
            "@erin:example.org": ["!e:example.org"],
        ]
        #expect(firstOutcome == .succeeded)
        #expect(outcome == .succeeded)
        #expect(harness.server.overwritten.map { $0["@erin:example.org"] } == [nil])
        #expect(harness.server.document(at: path).map { $0.isSameDocument(as: expected) } == true)
        #expect(harness.server.requests.filter { $0 == "PUT \(path)" }.count == 3)
    }

    /// DC 13.3: two admins' power-level edits both persist. The other admin's level set before Fabric's read is kept, and
    /// its stale whole-value write between Fabric's write and its read-back, which drops Fabric's level, is merged over
    /// again: the final `users` map is the one Fabric read plus both new levels, after exactly two `PUT`s.
    @Test func powerLevelEditErasedByAStaleWriteKeepsBothAdminsLevels() async throws {
        // Arrange
        let harness = try await DocumentHarness.make()
        let path = SharedDocumentEditTests.path(GetRoomStateWithKey(roomId: Self.room, eventType: try EventType("m.room.power_levels"), stateKey: StateKey("")))
        let before: JSONObject = ["users": ["@me:example.org": 100, "@dave:example.org": 10], "users_default": 0, "state_default": 50]
        harness.server.store(before, at: path)
        var stale = before
        stale["users"] = ["@me:example.org": 100, "@dave:example.org": 10, "@carol:example.org": 25]
        harness.server.overwriteAfterNextPut(at: path, with: stale)
        let edit = try await harness.submit(.powerLevels(Self.room, .setUser(Self.bob, try PowerLevel(50)), .none))

        // Act
        let outcome = try await harness.run(edit)

        // Assert
        var expected = before
        expected["users"] = ["@me:example.org": 100, "@dave:example.org": 10, "@carol:example.org": 25, "@bob:example.org": 50]
        #expect(outcome == .succeeded)
        #expect(harness.server.overwritten.map { ($0["users"]?.objectMember("@bob:example.org")) == nil } == [true])
        #expect(harness.server.document(at: path).map { $0.isSameDocument(as: expected) } == true)
        #expect(harness.server.requests.filter { $0 == "PUT \(path)" }.count == 2)
    }
}

/// One document of BB-A27: what the server holds first, Fabric's edit, the other device's change on top of what
/// landed, and the document both make.
enum LostWriteCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `m.direct`, which no device wrote before.
    case direct
    /// The room's power levels.
    case powerLevels
    /// The room's server ACL, which the room has none of yet.
    case serverACL

    /// The case's name in the test report.
    var testDescription: String { rawValue }

    /// The document's request path, as the memory server keys it.
    var path: String {
        get throws {
            switch self {
            case .direct:
                return SharedDocumentEditTests.path(GetAccountData(userId: DocumentHarness.me, type: "m.direct"))
            case .powerLevels:
                return SharedDocumentEditTests.path(
                    GetRoomStateWithKey(roomId: SharedDocumentRaceTests.room, eventType: try EventType("m.room.power_levels"), stateKey: StateKey("")))
            case .serverACL:
                return SharedDocumentEditTests.path(
                    GetRoomStateWithKey(roomId: SharedDocumentRaceTests.room, eventType: try EventType("m.room.server_acl"), stateKey: StateKey("")))
            }
        }
    }

    /// What the server holds before Fabric's edit; `nil` for none.
    var seed: JSONObject? {
        switch self {
        case .direct, .serverACL: nil
        case .powerLevels: ["users": ["@me:example.org": 100], "users_default": 0]
        }
    }

    /// Fabric's edit.
    var edit: SharedDocumentEdit {
        get throws {
            switch self {
            case .direct:
                return .direct(.add(SharedDocumentRaceTests.bob, try RoomId("!b:example.org")))
            case .powerLevels:
                return .powerLevels(SharedDocumentRaceTests.room, .setUser(SharedDocumentRaceTests.bob, try PowerLevel(50)), .none)
            case .serverACL:
                return .serverACL(
                    SharedDocumentRaceTests.room, .add(.deny, try ACLPattern("evil.example")), ServerACLGuard(keeping: SharedDocumentRaceTests.ownServer))
            }
        }
    }

    /// The other device's change to the document it reads after Fabric's write landed.
    func foreign(_ landed: JSONObject) throws -> JSONObject {
        var changed = landed
        switch self {
        case .direct:
            changed["@dave:example.org"] = ["!d:example.org"]
        case .powerLevels:
            guard case .some(.object(var users)) = landed["users"] else {
                throw RaceTestFailure.notAnObject("users")
            }
            users["@carol:example.org"] = 25
            changed["users"] = .object(users)
        case .serverACL:
            guard case .some(.array(let deny)) = landed["deny"] else {
                throw RaceTestFailure.notAnArray("deny")
            }
            changed["deny"] = .array(deny + ["bad.example"])
        }
        return changed
    }

    /// The document at the end: Fabric's effect and the other device's, nothing lost and nothing doubled.
    var expected: JSONObject {
        get throws {
            switch self {
            case .direct:
                return ["@bob:example.org": ["!b:example.org"], "@dave:example.org": ["!d:example.org"]]
            case .powerLevels:
                return ["users": ["@me:example.org": 100, "@bob:example.org": 50, "@carol:example.org": 25], "users_default": 0]
            case .serverACL:
                return ["allow": ["*"], "allow_ip_literals": true, "deny": ["evil.example", "bad.example"]]
            }
        }
    }
}

/// Why a case's foreign edit could not be built.
enum RaceTestFailure: Error {
    /// The member is not an object.
    case notAnObject(String)
    /// The member is not an array.
    case notAnArray(String)
}

/// Comparisons of documents as the tests make them.
extension JSONObject {
    /// Whether both objects have the same members whatever their order, nested objects compared the same way.
    func isSameDocument(as other: JSONObject) -> Bool {
        Set(keys) == Set(other.keys)
            && keys.allSatisfy { key in
                switch (self[key], other[key]) {
                case (.some(.object(let mine)), .some(.object(let theirs))): mine.isSameDocument(as: theirs)
                case (let mine, let theirs): mine == theirs
                }
            }
    }
}

/// Members of an object value.
extension JSONValue {
    /// The member `key` of an object value; `nil` for a value that is not an object or lacks it.
    func objectMember(_ key: JSONKey) -> JSONValue? {
        guard case .object(let object) = self else {
            return nil
        }
        return object[key]
    }
}
