import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Poll folds over reference relations (DC 8.10, MSC3381). The expected tally is MSC3381's rules applied
/// by hand to the scenario.
@Suite(.scratchDirectory)
struct PollFoldTests {
    /// Each voter's latest response counts in either spelling, a redacted response stops counting, a
    /// response without a valid answer is spoiled, an end event from anyone but the poll's sender is
    /// ignored and responses after the sender's end do not count.
    @Test func pollTallyFollowsLatestValidResponseUntilTheCreatorEndsIt() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("polls")
        let poll = EventID.make("poll")
        func reference() -> JSONValue {
            ["rel_type": "m.reference", "event_id": .string(poll.rawValue)]
        }
        func response(_ id: String, _ sender: UserId, _ answers: [JSONValue], at timestamp: Int64) -> TestEvent {
            TestEvent(
                id, type: "m.poll.response", sender: sender, timestamp: timestamp,
                content: ["m.relates_to": reference(), "m.selections": .array(answers)])
        }
        let start = TestEvent(
            "poll", type: "m.poll.start", sender: RelationsFixture.bob, timestamp: 10,
            content: [
                "m.poll": [
                    "kind": "m.disclosed", "max_selections": 1, "question": ["m.text": [["body": "Lunch?"]]],
                    "answers": [["m.id": "a", "m.text": [["body": "Soup"]]], ["m.id": "b", "m.text": [["body": "Salad"]]]],
                ]
            ])
        try await fixture.store(
            [
                start,
                response("alice-vote", RelationsFixture.alice, ["a", "b"], at: 100),
                TestEvent(
                    "carol-vote", type: "org.matrix.msc3381.poll.response", sender: RelationsFixture.carol, timestamp: 110,
                    content: ["m.relates_to": reference(), "org.matrix.msc3381.poll.response": ["answers": ["b"]]]),
                response("carol-change", RelationsFixture.carol, ["a"], at: 120),
                response("bob-spoiled", RelationsFixture.bob, ["zzz"], at: 130),
                TestEvent(
                    "carol-end", type: "m.poll.end", sender: RelationsFixture.carol, timestamp: 140,
                    content: ["m.relates_to": reference(), "m.poll.end": [:]]),
                TestEvent(
                    "bob-end", type: "m.poll.end", sender: RelationsFixture.bob, timestamp: 150,
                    content: ["m.relates_to": reference(), "m.poll.end": [:]]),
                response("alice-late", RelationsFixture.alice, ["b"], at: 160),
            ], in: room)
        try await fixture.store([.redaction("undo-change", of: "carol-change", sender: RelationsFixture.carol, timestamp: 170)], in: room)
        let fold = PollFold(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)

        // Act
        let read = try await fixture.read { snapshot throws(StoreFailure) in try fold.tally(of: poll, in: snapshot) }

        // Assert
        #expect(
            read
                == .tally(
                    PollTally(
                        answers: [PollAnswerVotes(answerID: "a", voters: 1), PollAnswerVotes(answerID: "b", voters: 1)], voters: 2,
                        spoiled: 1, undecrypted: 0, state: .ended(by: EventID.make("bob-end")), ownVote: .voted(["a"]))))
    }

    /// An event that is not a poll start reads as such instead of an empty tally.
    @Test func messageIsNotAPoll() async throws {
        // Arrange
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("not-poll")
        try await fixture.store([.message("plain", "hello")], in: room)
        let fold = PollFold(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)

        // Act
        let read = try await fixture.read { snapshot throws(StoreFailure) in
            [try fold.tally(of: EventID.make("plain"), in: snapshot), try fold.tally(of: EventID.make("absent"), in: snapshot)]
        }

        // Assert
        #expect(read == [.notAPoll, .notStored])
    }
}
