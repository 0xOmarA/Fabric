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
}
