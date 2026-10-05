import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Interning of room, user and event IDs (backbone 8.5, DC 2.5, 3.1).
@Suite(.scratchDirectory)
struct InterningTests {
    /// A room interned twice keeps its first integer, and the integer resolves back to the same ID in a later
    /// snapshot.
    @Test func roomInternedTwiceKeepsItsFirstInteger() async throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        let writer = try await fixture.writer()
        let room = try RoomId("!twice:example.org")

        // Act
        let first = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in try txn.intern(room) }
        let second = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in try txn.intern(room) }
        let reverse = try await fixture.readers().read { txn throws(StoreFailure) in try txn.identifier(of: first) }.value

        // Assert
        #expect(first == second)
        #expect(reverse == .interned(room))
    }

    /// Two room IDs that differ only by Unicode normalisation intern to two integers, and each resolves back
    /// to its own exact bytes (byte identity, backbone 8.5).
    @Test func identifiersDifferingOnlyByNormalisationInternSeparately() async throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        let writer = try await fixture.writer()
        let composed = try RoomId("!caf\u{00E9}:example.org")
        let decomposed = try RoomId("!cafe\u{0301}:example.org")

        // Act
        let nids = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            [try txn.intern(composed), try txn.intern(decomposed)]
        }
        let texts = try await fixture.readers().read { txn throws(StoreFailure) in
            try nids.map { nid throws(StoreFailure) -> [UInt8] in
                guard case .interned(let room) = try txn.identifier(of: nid) else {
                    return []
                }
                return Array(room.rawValue.utf8)
            }
        }.value

        // Assert
        #expect(nids[0] != nids[1])
        #expect(texts == [Array(composed.rawValue.utf8), Array(decomposed.rawValue.utf8)])
    }

    /// An event that arrives again in another room keeps the container room it was first received in.
    @Test func eventKeepsTheContainerRoomItWasFirstReceivedIn() async throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        let writer = try await fixture.writer()
        let event = try EventId("$moved")
        let rooms = [try RoomId("!first:example.org"), try RoomId("!second:example.org")]

        // Act
        let references = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            let first = try txn.intern(rooms[0])
            let second = try txn.intern(rooms[1])
            return [first, second, try txn.intern(event, receivedIn: first).container, try txn.intern(event, receivedIn: second).container]
        }

        // Assert
        #expect(references[2] == references[0])
        #expect(references[3] == references[0])
    }

    /// An identifier the store never interned is `notInterned`, and so is an integer no row has; neither is a
    /// failure (backbone 5.5).
    @Test func unknownIdentifierAndUnknownIntegerAreNotInterned() async throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        let user = try UserId("@nobody:example.org")
        let missing = try EventNid(999)

        // Act
        let answers = try await fixture.readers().read { txn throws(StoreFailure) in
            InternAnswers(user: try txn.lookup(user), event: try txn.identifier(of: missing))
        }.value

        // Assert
        #expect(answers.user == .notInterned)
        #expect(answers.event == .notInterned)
    }
}

/// Two lookups of one snapshot.
struct InternAnswers: Sendable {
    /// The user lookup.
    let user: InternLookup<UserNid>
    /// The reverse event lookup.
    let event: InternLookup<EventId>
}
