import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import Testing

/// A poll's start as Fabric sends it (MSC3381, DESIGN.md C44): the unstable spelling, since no room version supports
/// extensible events; the question and the answers under `org.matrix.msc1767.text`; the kind and the selection limit the
/// editor chose; a text fallback of the question and the numbered answers; the relation of the place it is written in.
struct PollStartCommandTests {
    /// The room.
    static let room = try! RoomId("!polls:example.org")

    /// The content of `command` as a poll start reads it back.
    static func start(of command: SendRoomEventCommand) throws -> PollStartContent {
        try PollStartContent(json: try JSONDocument.parse(JSONValue.object(command.content).encoded()).root)
    }

    /// A disclosed one-choice poll: `org.matrix.msc3381.poll.start` of kind `org.matrix.msc3381.poll.disclosed`, one
    /// selection, the answers in order with distinct IDs, the question readable by every client, the fallback text, an
    /// empty `m.mentions`, and an outgoing poll start with no relation.
    @Test func startCarriesTheUnstableSpellingTheQuestionAnswersAndAFallback() throws {
        // Arrange
        let poll = try #require(PollStartDraft(question: "Which day?", answers: ["Tuesday", "Wednesday", "Thursday"]))

        // Act
        let command = try SendRoomEventCommand.pollStart(room: Self.room, poll: poll, relation: .none)
        let start = try Self.start(of: command)

        // Assert
        #expect(command.eventType.rawValue == "org.matrix.msc3381.poll.start")
        #expect(command.kind == .poll)
        #expect(command.target == .none)
        #expect(start.naming == .unstable)
        #expect(start.poll.kind == "org.matrix.msc3381.poll.disclosed")
        #expect(start.poll.pollKind == .disclosed)
        #expect(start.poll.maxSelections == 1)
        #expect(start.poll.question.plainText == "Which day?")
        #expect(start.poll.answers.map(\.text.plainText) == ["Tuesday", "Wednesday", "Thursday"])
        #expect(Set(start.poll.answers.map(\.id)).count == 3)
        #expect(start.poll.answers.allSatisfy { $0.naming == .unstable })
        #expect(start.fallbackText?.plainText == "Which day?\n1. Tuesday\n2. Wednesday\n3. Thursday")
        #expect(start.mentions == MentionsContent())
    }

    /// An undisclosed poll that allows several answers says so in its kind and lets a vote choose every answer.
    @Test func undisclosedMultipleChoiceSetsTheKindAndTheLimit() throws {
        // Arrange
        let poll = try #require(PollStartDraft(question: "Snacks?", answers: ["Crisps", "Fruit", "Nuts"], disclosure: .undisclosed, allowsMultiple: true))

        // Act
        let start = try Self.start(of: try SendRoomEventCommand.pollStart(room: Self.room, poll: poll, relation: .none))

        // Assert
        #expect(start.poll.kind == "org.matrix.msc3381.poll.undisclosed")
        #expect(start.poll.pollKind == .undisclosed)
        #expect(start.poll.maxSelections == 3)
    }

    /// A poll written while replying carries the reply's relation and targets the message replied to; one written in a
    /// thread goes into the thread.
    @Test func startInAThreadOrAsAReplyCarriesTheRelation() throws {
        // Arrange
        let poll = try #require(PollStartDraft(question: "Lunch?", answers: ["Soup", "Salad"]))
        let original = try EventId("$original:example.org")
        let root = try EventId("$root:example.org")

        // Act
        let reply = try SendRoomEventCommand.pollStart(room: Self.room, poll: poll, relation: .reply(to: original))
        let thread = try SendRoomEventCommand.pollStart(room: Self.room, poll: poll, relation: .thread(root: root, fallback: root))

        // Assert
        #expect(reply.target == .event(original))
        #expect(reply.content["m.relates_to"] != nil)
        #expect(thread.thread == .thread(root: root))
        #expect(thread.content["m.relates_to"] != nil)
    }

    /// A poll needs a question and two to twenty answers, each trimmed, the empty ones left out.
    @Test func aPollNeedsAQuestionAndTwoToTwentyAnswers() {
        // Arrange
        let twentyOne = (1...21).map { "Answer \($0)" }

        // Act
        let trimmed = PollStartDraft(question: "  Lunch?\n", answers: [" Soup ", "", "Salad", "   "])
        let noQuestion = PollStartDraft(question: "   ", answers: ["Soup", "Salad"])
        let oneAnswer = PollStartDraft(question: "Lunch?", answers: ["Soup", " "])
        let tooMany = PollStartDraft(question: "Lunch?", answers: twentyOne)
        let twenty = PollStartDraft(question: "Lunch?", answers: Array(twentyOne.prefix(20)))

        // Assert
        #expect(trimmed?.question == "Lunch?")
        #expect(trimmed?.answers == ["Soup", "Salad"])
        #expect(noQuestion == nil)
        #expect(oneAnswer == nil)
        #expect(tooMany == nil)
        #expect(twenty?.answers.count == 20)
    }
}
