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

/// An event this Mac cannot decrypt whose relation in the clear says it is a reaction, an edit or a reference is no
/// message (the owner's reports R18 and R7): it draws no row of its own and does not count, so no "waiting for the key"
/// row appears and then vanishes under the reader. When its key arrives it applies as what it is. A reply in a thread
/// is a message and keeps its row. Over a real account store with EI's decryption and the counts projection.
@MainActor
@Suite(.scratchDirectory)
struct UnreadableRelationTests {
    /// The room.
    static let room = try! RoomId("!unreadable:example.org")

    /// Bob's message in the clear, then his reaction, edit, poll answer and thread reply, encrypted with a session this
    /// Mac has no key for: the main timeline shows the message alone, and the conversation counts the message alone (the
    /// thread reply is a message, counted in its thread, which the user does not follow).
    @Test func anUnreadableReactionEditOrReferenceDrawsNoRowAndDoesNotCount() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        var session = try Megolm.newOutbound()
        let events = try Self.relatedEvents(session: &session)
        try await store.sync([Self.message] + events.all)
        try await crypto.decrypt(events.all, in: Self.room)

        // Act
        let main = await TimelineProbe.open(store, room: Self.room)
        let badge = await MarkedUnreadListTests.rows(of: store).first { $0.id == Self.room }?.badge
        await store.release()

        // Assert
        #expect(main.events == ["$msg"], "\(main.events)")
        #expect(Self.notifying(badge) == 1, "\(String(describing: badge))")
    }

    /// Bob's encrypted message with the same events, then the key: the message shows its words, the reaction joins it,
    /// the edit replaces its text, the poll answer stays folded, and no row of theirs appeared in any window the timeline
    /// applied, before the key or after it.
    @Test func eachArrivingKeyAppliesAsWhatItsEventIsAndNoRowComesAndGoes() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let initial = try Megolm.newOutbound()
        var session = initial
        let bob = try SessionCreator.of(PresentationStore.bob, device: "BOBDEVICE")
        let message = try PresentationCrypto.encrypted(
            "$msg", in: Self.room, from: PresentationStore.bob, type: "m.room.message", content: #"{"msgtype":"m.text","body":"Offsite agenda"}"#,
            session: &session, at: 1_700_000_100_000)
        let events = try Self.relatedEvents(session: &session)
        let encrypted = [message, events.reaction, events.edit, events.answer]
        try await store.sync(encrypted)
        try await crypto.decrypt(encrypted, in: Self.room)
        let timeline = await TimelineProbe.open(store, room: Self.room)
        var windows: [[String]] = [timeline.events]

        // Act
        try await crypto.deliver(initial, room: Self.room, creator: bob, provenance: bob.direct)
        try await crypto.decrypt(encrypted, in: Self.room)
        await timeline.frames.run {
            windows.append(timeline.events)
            return timeline.content(of: "$msg")?.messageItem?.header.reactions.isEmpty == false
                && timeline.content(of: "$msg")?.messageItem?.document == RichContent.document(plainBody: "Offsite agenda, room 4")
        }
        let shown = timeline.content(of: "$msg")?.messageItem
        await store.release()

        // Assert
        #expect(Set(windows) == [["$msg"]], "\(windows)")
        #expect(shown?.header.reactions.map(\.key) == ["👍"])
        #expect(shown?.header.edit == .edited)
    }

    /// An event marked as a reaction in the clear that decrypts to a message after all: nothing before its key, then its
    /// row, and the conversation counts it from then.
    @Test func aReactionInTheClearThatDecryptsToAMessageShowsAndCountsOnceItsKeyComes() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let initial = try Megolm.newOutbound()
        var session = initial
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let odd = try PresentationCrypto.encrypted(
            "$odd", in: Self.room, from: PresentationStore.alice, type: "m.room.message", content: #"{"msgtype":"m.text","body":"Not a reaction"}"#,
            relatesTo: #"{"rel_type":"m.annotation","event_id":"$elsewhere","key":"x"}"#, session: &session, at: 1_700_000_200_000)
        try await store.sync([odd])
        try await crypto.decrypt([odd], in: Self.room)
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let before = timeline.events
        let badgeBefore = await MarkedUnreadListTests.rows(of: store).first { $0.id == Self.room }?.badge

        // Act
        try await crypto.deliver(initial, room: Self.room, creator: alice, provenance: alice.direct)
        try await crypto.decrypt([odd], in: Self.room)
        await timeline.frames.run { timeline.events.contains("$odd") }
        let badgeAfter = await MarkedUnreadListTests.rows(of: store).first { $0.id == Self.room }?.badge
        await store.release()

        // Assert
        #expect(before.isEmpty, "\(before)")
        #expect(badgeBefore == RoomBadge.none, "\(String(describing: badgeBefore))")
        #expect(timeline.events == ["$odd"])
        #expect(Self.notifying(badgeAfter) == 1, "\(String(describing: badgeAfter))")
    }

    /// Bob's message in the clear.
    static let message = TestMessage("$msg", in: room, from: PresentationStore.bob, body: "Offsite agenda", at: 1_700_000_100_000)

    /// Bob's encrypted reaction, edit and poll answer to his message and his reply in its thread, each relation in the
    /// clear.
    static func relatedEvents(session: inout MegolmOutboundState) throws -> (reaction: TestMessage, edit: TestMessage, answer: TestMessage, reply: TestMessage, all: [TestMessage]) {
        let reaction = try PresentationCrypto.encrypted(
            "$reaction", in: room, from: PresentationStore.bob, type: "m.reaction", content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$msg","key":"👍"}}"#,
            relatesTo: #"{"rel_type":"m.annotation","event_id":"$msg","key":"👍"}"#, session: &session, at: 1_700_000_200_000)
        let edit = try PresentationCrypto.encrypted(
            "$edit", in: room, from: PresentationStore.bob, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"* Offsite agenda, room 4","m.new_content":{"msgtype":"m.text","body":"Offsite agenda, room 4"}}"#,
            relatesTo: #"{"rel_type":"m.replace","event_id":"$msg"}"#, session: &session, at: 1_700_000_300_000)
        let answer = try PresentationCrypto.encrypted(
            "$answer", in: room, from: PresentationStore.bob, type: "org.matrix.msc3381.poll.response",
            content: #"{"org.matrix.msc3381.poll.response":{"answers":["a"]}}"#, relatesTo: #"{"rel_type":"m.reference","event_id":"$msg"}"#,
            session: &session, at: 1_700_000_400_000)
        let reply = try PresentationCrypto.encrypted(
            "$thread", in: room, from: PresentationStore.bob, type: "m.room.message", content: #"{"msgtype":"m.text","body":"Count me in"}"#,
            relatesTo: #"{"rel_type":"m.thread","event_id":"$msg"}"#, session: &session, at: 1_700_000_500_000)
        return (reaction, edit, answer, reply, [reaction, edit, answer, reply])
    }

    /// The number a notifying badge shows, exact or a lower bound; nil for any other badge.
    static func notifying(_ badge: RoomBadge?) -> Int? {
        switch badge {
        case .notify(.exact(let count))?, .notify(.atLeast(let count))?: count
        default: nil
        }
    }

    /// A store with the room joined.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Plans", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }
}
