import FabricCore
import FabricProtocol
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricPresentation

/// Poll Details read from the store (DESIGN.md C44, C66): each answer's voters, the latest vote first, with their names
/// in the room, and the joined members who have not voted, leaving out the people the account ignores; no "No Votes" in a
/// room of more than fifty joined members or one whose member list the store holds only in part.
@MainActor
@Suite(.scratchDirectory)
struct PollDetailsReadingTests {
    /// The room.
    static let room = try! RoomId("!details:example.org")
    /// Voters and members.
    static let carol = try! UserId("@carol:example.org")
    /// A voter.
    static let dan = try! UserId("@dan:example.org")
    /// A member the account ignores.
    static let erin = try! UserId("@erin:example.org")

    /// Carol and then Dan chose Tuesday and Alice Wednesday: Tuesday lists Dan before Carol, named; "No Votes" lists the
    /// account and Bob, and not Erin, whom the account ignores.
    @Test func listsEachAnswersVotersAndWhoHasNotVoted() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Details", members: [PresentationStore.alice, PresentationStore.bob, Self.carol, Self.dan, Self.erin])
        try await store.sync([
            Self.poll, Self.vote("$carol-vote", Self.carol, "tue", at: 110), Self.vote("$dan-vote", Self.dan, "tue", at: 120),
            Self.vote("$alice-vote", PresentationStore.alice, "wed", at: 130),
        ])
        try await store.ignore([Self.erin])

        // Act
        let details = await Self.reading(store).details(of: try EventId("$poll"))
        await store.release()

        // Assert
        guard case .details(let list) = details else {
            Issue.record("no details: \(details)")
            return
        }
        #expect(list.voters["tue"]?.map(\.user) == [Self.dan, Self.carol])
        #expect(list.voters["tue"]?.map(\.name) == [.named(UserText("Dan")), .named(UserText("Carol"))])
        #expect(list.voters["wed"]?.map(\.user) == [PresentationStore.alice])
        #expect(Set(list.noVotes?.map(\.user) ?? []) == [PresentationStore.me, PresentationStore.bob])
    }

    /// "No Votes" is left out of a room of fifty-one joined members, and of one whose member list was loaded lazily; the
    /// voters are still listed.
    @Test func noVotesIsLeftOutOfALargeRoomAndOfAPartialMemberList() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let many = try (1...50).map { try UserId("@member\($0):example.org") }
        let lazy = try RoomId("!lazy:example.org")
        try await store.join(Self.room, name: "Large", members: many)
        try await store.join(lazy, name: "Lazy", members: [PresentationStore.alice], lazyMembers: .lazy)
        try await store.sync([Self.poll, Self.vote("$carol-vote", many[0], "tue", at: 110)])
        try await store.sync([Self.poll(in: lazy), Self.vote("$alice-vote", PresentationStore.alice, "wed", at: 110, in: lazy)])

        // Act
        let large = await Self.reading(store).details(of: try EventId("$poll"))
        let partial = await PollDetailsReading(room: lazy, account: PresentationStore.me, readers: store.readers).details(of: try EventId("$poll-lazy"))
        await store.release()

        // Assert
        guard case .details(let largeList) = large, case .details(let partialList) = partial else {
            Issue.record("no details: \(large), \(partial)")
            return
        }
        #expect(largeList.voters["tue"]?.map(\.user) == [many[0]])
        #expect(largeList.noVotes == nil)
        #expect(partialList.voters["wed"]?.map(\.user) == [PresentationStore.alice])
        #expect(partialList.noVotes == nil)
    }

    /// A transient read failure has a remedy while a successful read of a missing tally is empty.
    @Test func distinguishesAReadFailureFromAnUnavailableTally() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Planning", members: [PresentationStore.alice])
        let reader = CountingReader(store.readers)
        let reading = PollDetailsReading(room: Self.room, account: PresentationStore.me, readers: reader)
        let poll = try EventId("$unavailable")

        // Act
        reader.failing(true)
        let failed = await reading.details(of: poll)
        reader.failing(false)
        let empty = await reading.details(of: poll)
        await store.release()

        // Assert
        #expect(failed == .failed)
        #expect(empty == .unknown)
    }

    /// The reading of the room for the account.
    static func reading(_ store: PresentationStore) -> PollDetailsReading {
        PollDetailsReading(room: room, account: PresentationStore.me, readers: store.readers)
    }

    /// Bob's disclosed poll `$poll` asking "Which day?" with Tuesday and Wednesday, in the room.
    static var poll: TestMessage {
        poll(in: room, id: "$poll")
    }

    /// Bob's disclosed poll in `room`, `$poll-lazy` unless given.
    static func poll(in room: RoomId, id: String = "$poll-lazy") -> TestMessage {
        TestMessage(
            id, in: room, from: PresentationStore.bob, type: "m.poll.start", extra: "",
            content: #"{"m.poll":{"kind":"m.disclosed","max_selections":1,"question":{"m.text":[{"body":"Which day?"}]},"answers":[{"m.id":"tue","m.text":[{"body":"Tuesday"}]},{"m.id":"wed","m.text":[{"body":"Wednesday"}]}]}}"#,
            at: 1_700_000_100_000)
    }

    /// A response of `sender` choosing `answer` at `at` seconds past the poll's minute, to `$poll` (or `$poll-lazy` in
    /// another room).
    static func vote(_ id: String, _ sender: UserId, _ answer: String, at seconds: Int64, in room: RoomId = room) -> TestMessage {
        let poll = room == Self.room ? "$poll" : "$poll-lazy"
        return TestMessage(
            id, in: room, from: sender, type: "m.poll.response", extra: "",
            content: #"{"m.relates_to":{"rel_type":"m.reference","event_id":"\#(poll)"},"m.selections":["\#(answer)"]}"#,
            at: 1_700_000_000_000 + seconds * 1_000)
    }
}
