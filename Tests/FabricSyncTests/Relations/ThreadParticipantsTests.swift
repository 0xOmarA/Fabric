import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The people the Threads tab's card names for a thread (R8): the root's sender, then each person who replied in the
/// order of their first reply, each once, the account last; a removed reply names nobody.
@Suite(.scratchDirectory)
struct ThreadParticipantsTests {
    /// Bob roots a thread. Alice (the account) replies first, then Carol, then Carol again, then a stranger whose reply is
    /// removed, then Bob; Dave only reacts to the root. The people are Bob, Carol, then alice last: the account moves to
    /// the end although she replied first, the stranger is gone with the removed reply, Carol counts once, Bob, who
    /// replied, stays first as the root's sender, and Dave's reaction names nobody.
    @Test func peopleAreTheRootSenderThenRepliersOnceWithTheAccountLast() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("people")
        let stranger = UserID.make("@stranger:fabric.test")
        let events: [TestEvent] = [
            .message("root", "topic", sender: RelationsFixture.bob, timestamp: 1_000),
            .threadReply("r1", root: "root", "one", sender: RelationsFixture.alice, timestamp: 2_000),
            .threadReply("r2", root: "root", "two", sender: RelationsFixture.carol, timestamp: 3_000),
            .threadReply("r3", root: "root", "three", sender: RelationsFixture.carol, timestamp: 4_000),
            .threadReply("r4", root: "root", "four", sender: stranger, timestamp: 5_000),
            .threadReply("r5", root: "root", "five", sender: RelationsFixture.bob, timestamp: 6_000),
            .redaction("gone", of: "r4", sender: stranger, timestamp: 7_000),
            .message("elsewhere", "not in the thread", sender: UserID.make("@dave:fabric.test"), timestamp: 8_000),
            .reaction("thumb", to: "root", key: "👍", sender: UserID.make("@dave:fabric.test")),
        ]

        // Act
        try await fixture.store(events, in: room)
        let people = try await fixture.read { snapshot throws(StoreFailure) in
            try ThreadParticipants.of(root: EventID.make("root"), own: RelationsFixture.alice, in: snapshot)
        }
        let unknown = try await fixture.read { snapshot throws(StoreFailure) in
            try ThreadParticipants.of(root: EventID.make("no-such-root"), own: RelationsFixture.alice, in: snapshot)
        }

        // Assert
        #expect(people == [RelationsFixture.bob, RelationsFixture.carol, RelationsFixture.alice])
        #expect(unknown.isEmpty)
    }
}
