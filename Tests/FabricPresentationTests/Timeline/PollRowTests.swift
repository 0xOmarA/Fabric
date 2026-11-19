import FabricCore
import FabricProtocol
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricPresentation

/// A poll's row read from the store (DESIGN.md C44, MSC3381): a start in the unstable spelling, which most clients and
/// Fabric itself send, carries its reactions, its votes and its sender's edit like a message; an edit rewords the question
/// and the answers it keeps by ID, and never changes which answers a vote counts for.
///
/// Breakage (2026-11-16, before the fix): the rows read reactions, threads and edits only for `m.poll.start`, so an
/// `org.matrix.msc3381.poll.start` showed no reactions and no edit, and the first expectation on its reactions failed.
@MainActor
@Suite(.scratchDirectory)
struct PollRowTests {
    /// The room.
    static let room = try! RoomId("!polls:example.org")

    /// An unstable start by Bob asking `question` with answers `tue` and `wed` worded `answers`, as content JSON.
    static func start(_ question: String, _ answers: [String]) -> String {
        let listed = zip(["tue", "wed"], answers).map { #"{"id":"\#($0.0)","org.matrix.msc1767.text":"\#($0.1)"}"# }.joined(separator: ",")
        return #"{"org.matrix.msc1767.text":"\#(question)","org.matrix.msc3381.poll.start":{"kind":"org.matrix.msc3381.poll.disclosed","max_selections":1,"question":{"org.matrix.msc1767.text":"\#(question)"},"answers":[\#(listed)]}}"#
    }

    /// Bob's unstable poll with Alice's reaction and vote, then his edit, which rewords the question and Wednesday and
    /// offers an answer of a new ID: the row shows the reaction, the edit mark, the new question and Wednesday's new
    /// words, keeps the original two answers by ID, and counts Alice's vote.
    @Test func unstablePollCarriesItsReactionsVotesAndEdit() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Polls", members: [PresentationStore.alice, PresentationStore.bob])
        let edited = Self.start("Which day works?", ["Tuesday", "Wed (late)"]).replacingOccurrences(
            of: #"]}}"#, with: #",{"id":"thu","org.matrix.msc1767.text":"Thursday"}]}}"#)
        try await store.sync([
            TestMessage(
                "$poll", in: Self.room, from: PresentationStore.bob, type: "org.matrix.msc3381.poll.start", extra: "",
                content: Self.start("Which day?", ["Tuesday", "Wednesday"]), at: 1_700_000_100_000),
            TestMessage.reaction("$like", to: "$poll", key: "👍", in: Self.room, from: PresentationStore.alice, at: 1_700_000_110_000),
            TestMessage(
                "$vote", in: Self.room, from: PresentationStore.alice, type: "org.matrix.msc3381.poll.response", extra: "",
                content: #"{"m.relates_to":{"rel_type":"m.reference","event_id":"$poll"},"org.matrix.msc3381.poll.response":{"answers":["wed"]}}"#,
                at: 1_700_000_120_000),
            TestMessage(
                "$edit", in: Self.room, from: PresentationStore.bob, type: "org.matrix.msc3381.poll.start", extra: "",
                content: #"{"org.matrix.msc1767.text":"* Which day works?","m.new_content":\#(edited),"m.relates_to":{"rel_type":"m.replace","event_id":"$poll"}}"#,
                at: 1_700_000_130_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let content = timeline.content(of: "$poll")
        let editRow = timeline.content(of: "$edit")
        await store.release()

        // Assert
        guard case .poll(let poll)? = content else {
            Issue.record("the poll is not a poll row: \(String(describing: content))")
            return
        }
        #expect(poll.header.reactions.map(\.key) == ["👍"])
        #expect(poll.header.edit == .edited)
        #expect(poll.question == UserText("Which day works?"))
        #expect(poll.answers == [PollItemAnswer(id: "tue", text: UserText("Tuesday")), PollItemAnswer(id: "wed", text: UserText("Wed (late)"))])
        #expect(poll.tally?.answers.map(\.voters) == [0, 1])
        #expect(editRow == nil)
    }

    /// Each answer's row carries its first three voters, the latest first, with their names and pictures in the room,
    /// while the tally still counts every voter.
    @Test func eachAnswerCarriesItsFirstThreeVotersNamedWithTheirPictures() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let people = ["carol", "dan", "erin", "fay"]
        let users = try people.map { try UserId("@\($0):example.org") }
        try await store.join(
            Self.room, name: "Polls", members: [PresentationStore.alice, PresentationStore.bob], state: people.map { Self.member($0) })
        let votes = zip(people, users).enumerated().map { index, voter in
            Self.vote("$vote-\(voter.0)", from: voter.1, "tue", at: 1_700_000_110_000 + Int64(index) * 1_000)
        }
        try await store.sync(
            [
                TestMessage(
                    "$poll", in: Self.room, from: PresentationStore.bob, type: "org.matrix.msc3381.poll.start", extra: "",
                    content: Self.start("Which day?", ["Tuesday", "Wednesday"]), at: 1_700_000_100_000)
            ] + votes + [Self.vote("$vote-alice", from: PresentationStore.alice, "wed", at: 1_700_000_200_000)])

        // Act
        let content = await TimelineProbe.open(store, room: Self.room).content(of: "$poll")
        await store.release()

        // Assert
        guard case .poll(let poll)? = content else {
            Issue.record("the poll is not a poll row: \(String(describing: content))")
            return
        }
        #expect(poll.tally?.answers.map(\.voters) == [4, 1])
        #expect(
            poll.faces["tue"] == [
                PollVoter(user: users[3], name: UserText("Fay"), avatar: try MxcUri("mxc://example.org/fay")),
                PollVoter(user: users[2], name: UserText("Erin"), avatar: try MxcUri("mxc://example.org/erin")),
                PollVoter(user: users[1], name: UserText("Dan"), avatar: try MxcUri("mxc://example.org/dan")),
            ])
        #expect(poll.faces["wed"]?.map(\.user) == [PresentationStore.alice])
    }

    /// A stable response of `sender` to `$poll` choosing `answer`.
    static func vote(_ id: String, from sender: UserId, _ answer: String, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: sender, type: "m.poll.response", extra: "",
            content: #"{"m.relates_to":{"rel_type":"m.reference","event_id":"$poll"},"m.selections":["\#(answer)"]}"#, at: timestamp)
    }

    /// The joined member event of `name` (its user ID `@name:example.org`), named with a capital and with a picture of
    /// that name.
    static func member(_ name: String) -> String {
        let user = "@\(name):example.org"
        let shown = name.prefix(1).uppercased() + name.dropFirst()
        return #"{"event_id":"$member-\#(name)","type":"m.room.member","state_key":"\#(user)","sender":"\#(user)","origin_server_ts":1700000000000,"content":{"membership":"join","displayname":"\#(shown)","avatar_url":"mxc://example.org/\#(name)"}}"#
    }
}
