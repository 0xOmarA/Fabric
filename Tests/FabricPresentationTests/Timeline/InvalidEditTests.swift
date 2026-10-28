import FabricCore
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Edits the relations index refuses (DC 8.2, `RelationInvalidReason`): the spec ignores an invalid relationship and
/// shows the events independently (`_index.md` "Forming relationships between events"), so the refused edit shows as an
/// ordinary message from its own top-level content and the original keeps its own. An edit whose original is not stored
/// yet cannot be judged and stays folded. Through `TimelineModel` over a store whose relation rows DC's index wrote.
@MainActor
@Suite(.scratchDirectory)
struct InvalidEditTests {
    /// The room.
    static let room = try! RoomId("!invalid:example.org")

    /// Bob edits Alice's message: the edit is ignored, shows as Bob's own "* …" message, and Alice's keeps her text.
    @Test func editFromAnotherSenderShowsAsItsOwnMessage() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$orig", in: Self.room, from: PresentationStore.alice, body: "hello", at: 1_700_000_100_000),
            Self.edit("$edit", of: "$orig", from: PresentationStore.bob, body: "hijacked", at: 1_700_000_200_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let original = timeline.content(of: "$orig")?.messageItem
        let edit = timeline.content(of: "$edit")?.messageItem
        await store.release()

        // Assert
        #expect(timeline.events == ["$orig", "$edit"])
        #expect(original?.document == RichContent.document(plainBody: "hello"))
        #expect(original?.header.edit == .unedited)
        #expect(edit?.document == RichContent.document(plainBody: "* hijacked"))
        #expect(edit?.header.sender == PresentationStore.bob)
    }

    /// An edit naming a state event shows as its own message.
    @Test func editOfAStateEventShowsAsItsOwnMessage() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            .state("$topic", type: "m.room.topic", key: "", in: Self.room, content: #"{"topic":"plans"}"#, at: 1_700_000_100_000),
            Self.edit("$edit", of: "$topic", from: PresentationStore.alice, body: "new plans", at: 1_700_000_200_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let edit = timeline.content(of: "$edit")?.messageItem
        await store.release()

        // Assert
        #expect(edit?.document == RichContent.document(plainBody: "* new plans"))
        #expect(timeline.content(of: "$topic")?.stateChange == .topic(UserText("plans")))
    }

    /// An edit of an edit is ignored and shows as its own message; the first, valid edit still folds.
    @Test func editOfAnEditShowsAsItsOwnMessage() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$orig", in: Self.room, from: PresentationStore.alice, body: "one", at: 1_700_000_100_000),
            Self.edit("$first", of: "$orig", from: PresentationStore.alice, body: "two", at: 1_700_000_200_000),
            Self.edit("$second", of: "$first", from: PresentationStore.alice, body: "three", at: 1_700_000_300_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let second = timeline.content(of: "$second")?.messageItem
        await store.release()

        // Assert
        #expect(timeline.events == ["$orig", "$second"])
        #expect(timeline.content(of: "$orig")?.messageItem?.document == RichContent.document(plainBody: "two"))
        #expect(second?.document == RichContent.document(plainBody: "* three"))
    }

    /// An edit without `m.new_content` is ignored and shows as its own message.
    @Test func editWithoutNewContentShowsAsItsOwnMessage() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$orig", in: Self.room, from: PresentationStore.alice, body: "hello", at: 1_700_000_100_000),
            TestMessage(
                "$edit", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"* oops","m.relates_to":{"rel_type":"m.replace","event_id":"$orig"}}"#, at: 1_700_000_200_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let edit = timeline.content(of: "$edit")?.messageItem
        await store.release()

        // Assert
        #expect(timeline.events == ["$orig", "$edit"])
        #expect(edit?.document == RichContent.document(plainBody: "* oops"))
        #expect(timeline.content(of: "$orig")?.messageItem?.header.edit == .unedited)
    }

    /// An edit of an event the store has not seen cannot be judged yet: it stays folded and shows no row.
    @Test func editWhoseOriginalIsNotStoredStaysHidden() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$before", in: Self.room, from: PresentationStore.alice, body: "before", at: 1_700_000_100_000),
            Self.edit("$edit", of: "$unseen", from: PresentationStore.alice, body: "fixed", at: 1_700_000_200_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        await store.release()

        // Assert
        #expect(timeline.events == ["$before"])
    }

    /// A valid edit folds into its original, which shows the new text.
    @Test func validEditStaysHidden() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$orig", in: Self.room, from: PresentationStore.alice, body: "hello", at: 1_700_000_100_000),
            Self.edit("$edit", of: "$orig", from: PresentationStore.alice, body: "hello there", at: 1_700_000_200_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let original = timeline.content(of: "$orig")?.messageItem
        await store.release()

        // Assert
        #expect(timeline.events == ["$orig"])
        #expect(original?.document == RichContent.document(plainBody: "hello there"))
        #expect(original?.header.edit == .edited)
    }

    /// A store with the room joined.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Invalid", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }

    /// An edit (`m.replace`) of `target` by `sender` to `body`, with the "* " fallback body.
    static func edit(_ id: String, of target: String, from sender: UserId, body: String, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: sender,
            content: #"{"msgtype":"m.text","body":"* \#(body)","m.new_content":{"msgtype":"m.text","body":"\#(body)"},"m.relates_to":{"rel_type":"m.replace","event_id":"\#(target)"}}"#,
            at: timestamp)
    }
}
