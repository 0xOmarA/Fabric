import FabricCore
import FabricCrypto
import FabricE2EE
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Applying edits (`event_replacements.md`): an encrypted edit is recognised from its cleartext `m.relates_to` (lines 78,
/// 119) and folds into its original like a clear one; `m.new_content` replaces the original's content entirely, apart
/// from `m.relates_to`, which stays the original's (130 to 134, 368 to 373). Over a real account store with EI's
/// decryption service.
@MainActor
@Suite(.scratchDirectory)
struct EditApplicationTests {
    /// The room.
    static let room = try! RoomId("!edits:example.org")

    /// Alice's encrypted message and her encrypted edit of it: one row, the original's, showing the edited text.
    @Test func decryptedEditIsHiddenAndItsOriginalShowsTheEditedText() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let original = try PresentationCrypto.encrypted(
            "$orig", in: Self.room, from: PresentationStore.alice, type: "m.room.message", content: #"{"msgtype":"m.text","body":"see you at 5"}"#,
            session: &session, at: 1_700_000_100_000)
        let edit = try PresentationCrypto.encrypted(
            "$edit", in: Self.room, from: PresentationStore.alice, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"* see you at 6","m.new_content":{"msgtype":"m.text","body":"see you at 6"}}"#,
            relatesTo: #"{"rel_type":"m.replace","event_id":"$orig"}"#, session: &session, at: 1_700_000_200_000)
        try await crypto.deliver(initial, room: Self.room, creator: alice, provenance: alice.direct)
        try await store.sync([original, edit])
        try await crypto.decrypt([original, edit], in: Self.room)

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let shown = timeline.content(of: "$orig")?.messageItem
        await store.release()

        // Assert
        #expect(timeline.events == ["$orig"])
        #expect(shown?.document == RichContent.document(plainBody: "see you at 6"))
        #expect(shown?.header.edit == .edited)
    }

    /// The same inside a thread: the thread's timeline shows the in-thread message once, with the edited text.
    @Test func decryptedEditInThreadIsHidden() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let reply = try PresentationCrypto.encrypted(
            "$inthread", in: Self.room, from: PresentationStore.alice, type: "m.room.message", content: #"{"msgtype":"m.text","body":"blue"}"#,
            relatesTo: #"{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}"#, session: &session,
            at: 1_700_000_200_000)
        let edit = try PresentationCrypto.encrypted(
            "$inthreadedit", in: Self.room, from: PresentationStore.alice, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"* green","m.new_content":{"msgtype":"m.text","body":"green"}}"#,
            relatesTo: #"{"rel_type":"m.replace","event_id":"$inthread"}"#, session: &session, at: 1_700_000_300_000)
        try await crypto.deliver(initial, room: Self.room, creator: alice, provenance: alice.direct)
        try await store.sync([TestMessage("$root", in: Self.room, body: "which colour?", at: 1_700_000_100_000), reply, edit])
        try await crypto.decrypt([reply, edit], in: Self.room)
        let root = try EventId("$root")
        let batch = ThreadLiveBatch(room: Self.room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        let replies = [ThreadLiveReply(event: try EventId("$inthread"), root: root), ThreadLiveReply(event: try EventId("$inthreadedit"), root: root)]
        try await store.write { txn throws(StoreFailure) in try ThreadOrder.appendLive(replies, batch: batch, in: &txn) }

        // Act
        let thread = await TimelineProbe.open(store, room: Self.room, thread: .thread(root: root))
        let shown = thread.content(of: "$inthread")?.messageItem
        await store.release()

        // Assert
        #expect(!thread.events.contains("$inthreadedit"))
        #expect(thread.events.contains("$inthread"))
        #expect(shown?.document == RichContent.document(plainBody: "green"))
    }

    /// The account's newest event is its own encrypted edit: the newest own message row, the one Up arrow and Edit Last
    /// Message pick, is the original, never the edit (whose edit would be an edit of an edit).
    @Test func decryptedEditIsNotTheLastOwnMessageToEdit() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let me = try SessionCreator.of(PresentationStore.me, device: "OTHERDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let original = try PresentationCrypto.encrypted(
            "$mine", in: Self.room, from: PresentationStore.me, type: "m.room.message", content: #"{"msgtype":"m.text","body":"draft"}"#,
            session: &session, at: 1_700_000_100_000)
        let edit = try PresentationCrypto.encrypted(
            "$mineedit", in: Self.room, from: PresentationStore.me, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"* final","m.new_content":{"msgtype":"m.text","body":"final"}}"#,
            relatesTo: #"{"rel_type":"m.replace","event_id":"$mine"}"#, session: &session, at: 1_700_000_200_000)
        try await crypto.deliver(initial, room: Self.room, creator: me, provenance: me.direct)
        try await store.sync([original, edit])
        try await crypto.decrypt([original, edit], in: Self.room)

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let newestOwn = timeline.rows.last { $0.content.messageItem?.header.authorship == .own }
        await store.release()

        // Assert
        #expect(newestOwn?.id == .item(.event(try EventId("$mine"))))
        #expect(newestOwn?.content.messageItem?.document == RichContent.document(plainBody: "final"))
    }

    /// The original is formatted; the edit's `m.new_content` has only a plain body: the row shows no formatting.
    @Test func editReplacesFormattedBodyEntirely() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage(
                "$orig", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"hello","format":"org.matrix.custom.html","formatted_body":"<b>hello</b>"}"#, at: 1_700_000_100_000),
            TestMessage(
                "$edit", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"* plain now","m.new_content":{"msgtype":"m.text","body":"plain now"},"m.relates_to":{"rel_type":"m.replace","event_id":"$orig"}}"#,
                at: 1_700_000_200_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let shown = timeline.content(of: "$orig")?.messageItem
        await store.release()

        // Assert
        #expect(shown?.document == RichContent.document(plainBody: "plain now"))
    }

    /// The original mentions Bob and the account; the edit's new content mentions only Bob: the row mentions only Bob.
    @Test func editDropsMentionsTheNewContentOmits() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage(
                "$orig", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"Bob and Me","m.mentions":{"user_ids":["@bob:example.org","@me:example.org"]}}"#, at: 1_700_000_100_000),
            TestMessage(
                "$edit", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"* Bob","m.new_content":{"msgtype":"m.text","body":"Bob","m.mentions":{"user_ids":["@bob:example.org"]}},"m.mentions":{},"m.relates_to":{"rel_type":"m.replace","event_id":"$orig"}}"#,
                at: 1_700_000_200_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let shown = timeline.content(of: "$orig")?.messageItem
        await store.release()

        // Assert
        #expect(shown?.mentions == DocumentMentions(users: [PresentationStore.bob], room: .absent))
    }

    /// The original replies to Bob's message; the edit carries no `m.in_reply_to`: the row keeps its quote.
    @Test func editedReplyKeepsItsQuote() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$target", in: Self.room, from: PresentationStore.bob, body: "pizza?", at: 1_700_000_050_000),
            TestMessage(
                "$orig", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"sure","m.relates_to":{"m.in_reply_to":{"event_id":"$target"}}}"#, at: 1_700_000_100_000),
            TestMessage(
                "$edit", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"* sure, at 8","m.new_content":{"msgtype":"m.text","body":"sure, at 8"},"m.relates_to":{"rel_type":"m.replace","event_id":"$orig"}}"#,
                at: 1_700_000_200_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let shown = timeline.content(of: "$orig")?.messageItem
        await store.release()

        // Assert
        #expect(shown?.document == RichContent.document(plainBody: "sure, at 8"))
        #expect(ReplyKindQuoteTests.quotedText(shown?.reply) == "pizza?")
    }

    /// The edit's `m.new_content` carries an `m.relates_to` of its own (a reply to another event inside a thread): it is
    /// ignored, so the quote stays the original's and the row stays in the main timeline.
    @Test func relatesToInsideNewContentIsIgnored() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([
            TestMessage("$target", in: Self.room, from: PresentationStore.bob, body: "pizza?", at: 1_700_000_050_000),
            TestMessage("$other", in: Self.room, from: PresentationStore.bob, body: "or pasta?", at: 1_700_000_060_000),
            TestMessage(
                "$orig", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"sure","m.relates_to":{"m.in_reply_to":{"event_id":"$target"}}}"#, at: 1_700_000_100_000),
            TestMessage(
                "$edit", in: Self.room, from: PresentationStore.alice,
                content: #"{"msgtype":"m.text","body":"* sure!","m.new_content":{"msgtype":"m.text","body":"sure!","m.relates_to":{"rel_type":"m.thread","event_id":"$other","m.in_reply_to":{"event_id":"$other"}}},"m.relates_to":{"rel_type":"m.replace","event_id":"$orig"}}"#,
                at: 1_700_000_200_000),
        ])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let shown = timeline.content(of: "$orig")?.messageItem
        await store.release()

        // Assert
        #expect(shown?.document == RichContent.document(plainBody: "sure!"))
        #expect(ReplyKindQuoteTests.quotedText(shown?.reply) == "pizza?")
        #expect(timeline.events == ["$target", "$other", "$orig"])
    }

    /// A store with the room joined.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Edits", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }
}
