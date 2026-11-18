import FabricCore
import FabricCrypto
import FabricPresentation
import FabricRichText
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A reaction, a poll vote or an edit that is taken back shows nothing, as it showed nothing before: it is never drawn
/// as a deleted message (owner report R19 of 2026-11-17). An encrypted event's redaction strips its cleartext
/// `m.relates_to`, so the store records what the relation was as the redaction is applied (`redacted_relation`), the
/// relations index keeps a row of that type from it and the timeline reads it; nothing counts from the kept row, and no row of the store holds
/// the reaction's key afterwards. A removed message still shows as removed, and so does a reaction this Mac only ever
/// received already removed: nothing it holds says that event was a reaction.
///
/// Breakage (develop 335752b4db, before the fix): the relation row was deleted with the redaction, the redacted
/// `m.room.encrypted` event read as a removed message, and every test here that removes a reaction, a vote or an edit
/// saw a "This message was deleted." row appear.
@MainActor
@Suite(.scratchDirectory)
struct RemovedRelationTimelineTests {
    /// The room.
    static let room = try! RoomId("!removed:example.org")
    /// The reaction's key: plain ASCII, so a scan of the store's bytes finds it however a column holds text.
    static let key = "flamingo-ok"

    /// An encrypted reaction to Bob's message, removed by the one who sent it: before the removal the message shows one
    /// pill, and from the frame the removal arrives in to the window it brings, every frame shows the message alone,
    /// with no pill and no deleted row. Run for the Fabric that sent the reaction (the account's own) and for a second
    /// Fabric in the room (Alice's reaction as the account sees it).
    @Test(arguments: [PresentationStore.me, PresentationStore.alice])
    func removedReactionLeavesNoRowInAnyFrame(_ sender: UserId) async throws {
        // Arrange
        let store = try await Self.store()
        let reaction = try await Self.reacted(sender, as: "$reaction", in: store)
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let before = timeline.events
        let pillsBefore = timeline.content(of: "$message")?.messageItem?.header.reactions.map(\.count)

        // Act
        try await store.sync([Self.redaction("$removal", of: reaction, by: sender, at: 1_700_000_300_000)])
        let frames = await Self.framesUntilNextWindow(timeline)
        let pillsAfter = timeline.content(of: "$message")?.messageItem?.header.reactions.map(\.count)
        await store.release()

        // Assert
        #expect(before == ["$message"])
        #expect(pillsBefore == [1])
        #expect(frames.count > 1, "the removal brought no new window")
        #expect(frames.allSatisfy { $0 == ["$message"] }, "a frame showed another row: \(frames)")
        #expect(pillsAfter == [])
    }

    /// Two people reacted with the same key and Alice takes hers back: the pill goes from 2 to 1 and names Bob only;
    /// the kept row of Alice's reaction is counted nowhere.
    @Test func removedReactionLeavesTheOthersCountAndNames() async throws {
        // Arrange
        let store = try await Self.store()
        let alices = try await Self.reacted(PresentationStore.alice, as: "$alice-reaction", in: store)
        _ = try await Self.reacted(PresentationStore.bob, as: "$bob-reaction", in: store, sendMessage: false)
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let before = timeline.content(of: "$message")?.messageItem?.header.reactions.first

        // Act
        try await store.sync([Self.redaction("$removal", of: alices, by: PresentationStore.alice, at: 1_700_000_300_000)])
        await timeline.nextWindow()
        let after = timeline.content(of: "$message")?.messageItem?.header.reactions.first
        let events = timeline.events
        await store.release()

        // Assert
        #expect(before?.count == 2)
        #expect(Self.namedCount(before?.reactors) == 2)
        #expect(after?.count == 1)
        #expect(Self.namedCount(after?.reactors) == 1)
        #expect(events == ["$message"])
    }

    /// A removal removes: after Alice takes her reaction back, no row of any table holds its key. The same scan finds the
    /// key before the removal, so it reads where the key was. It reads rows, not the file's free pages or its write-ahead
    /// file: the store sets no `secure_delete`, so a deleted row's bytes stay there until SQLite reuses the page, as a
    /// deleted message's text does; the reaction is removed as a message is.
    @Test func removedReactionLeavesNoKeyInAnyRow() async throws {
        // Arrange
        let store = try await Self.store()
        let reaction = try await Self.reacted(PresentationStore.alice, as: "$reaction", in: store)
        let before = try Self.tablesHolding(Self.key, in: store)

        // Act
        try await store.sync([Self.redaction("$removal", of: reaction, by: PresentationStore.alice, at: 1_700_000_300_000)])
        await store.release()
        let after = try Self.tablesHolding(Self.key, in: store)

        // Assert
        #expect(!before.isEmpty, "the scan found the key nowhere before the removal")
        #expect(after == [], "the removed reaction's key is still stored in \(after)")
    }

    /// An encrypted poll vote taken back: the poll counts no vote, and no frame shows a row for the vote.
    @Test func removedPollVoteLeavesNoRowInAnyFrame() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let poll = TestMessage(
            "$poll", in: Self.room, from: PresentationStore.bob, type: "org.matrix.msc3381.poll.start", extra: "",
            content: PollRowTests.start("Which day?", ["Tuesday", "Wednesday"]), at: 1_700_000_100_000)
        let vote = try PresentationCrypto.encrypted(
            "$vote", in: Self.room, from: PresentationStore.alice, type: "org.matrix.msc3381.poll.response",
            content: #"{"m.relates_to":{"rel_type":"m.reference","event_id":"$poll"},"org.matrix.msc3381.poll.response":{"answers":["wed"]}}"#,
            relatesTo: #"{"rel_type":"m.reference","event_id":"$poll"}"#, session: &session, at: 1_700_000_200_000)
        try await crypto.deliver(initial, room: Self.room, creator: alice, provenance: alice.direct)
        try await store.sync([poll, vote])
        try await crypto.decrypt([vote], in: Self.room)
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let before = timeline.events
        let votesBefore = Self.votes(timeline.content(of: "$poll"))

        // Act
        try await store.sync([Self.redaction("$removal", of: vote, by: PresentationStore.alice, at: 1_700_000_300_000)])
        let frames = await Self.framesUntilNextWindow(timeline)
        let votesAfter = Self.votes(timeline.content(of: "$poll"))
        await store.release()

        // Assert
        #expect(before == ["$poll"])
        #expect(votesBefore == [0, 1])
        #expect(frames.allSatisfy { $0 == ["$poll"] }, "a frame showed another row: \(frames)")
        #expect(votesAfter == [0, 0])
    }

    /// An encrypted edit taken back: the message shows its first words again, unedited, and no frame shows a row for
    /// the edit.
    @Test func removedEditLeavesNoRowInAnyFrame() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let original = try PresentationCrypto.encrypted(
            "$message", in: Self.room, from: PresentationStore.alice, type: "m.room.message", content: #"{"msgtype":"m.text","body":"see you at 5"}"#,
            session: &session, at: 1_700_000_100_000)
        let edit = try PresentationCrypto.encrypted(
            "$edit", in: Self.room, from: PresentationStore.alice, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"* see you at 6","m.new_content":{"msgtype":"m.text","body":"see you at 6"}}"#,
            relatesTo: #"{"rel_type":"m.replace","event_id":"$message"}"#, session: &session, at: 1_700_000_200_000)
        try await crypto.deliver(initial, room: Self.room, creator: alice, provenance: alice.direct)
        try await store.sync([original, edit])
        try await crypto.decrypt([original, edit], in: Self.room)
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let before = timeline.content(of: "$message")?.messageItem

        // Act
        try await store.sync([Self.redaction("$removal", of: edit, by: PresentationStore.alice, at: 1_700_000_300_000)])
        let frames = await Self.framesUntilNextWindow(timeline)
        let after = timeline.content(of: "$message")?.messageItem
        await store.release()

        // Assert
        #expect(before?.document == RichContent.document(plainBody: "see you at 6"))
        #expect(frames.allSatisfy { $0 == ["$message"] }, "a frame showed another row: \(frames)")
        #expect(after?.document == RichContent.document(plainBody: "see you at 5"))
        #expect(after?.header.edit == .unedited)
    }

    /// An encrypted reaction this Mac first receives together with its removal, its full copy and the redaction in one
    /// sync, leaves no row: the relation is recorded as the redaction is applied, before the bytes forget it.
    @Test func aReactionReceivedWithItsRemovalLeavesNoRow() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let relation = #"{"rel_type":"m.annotation","event_id":"$message","key":"\#(Self.key)"}"#
        let reaction = try PresentationCrypto.encrypted(
            "$reaction", in: Self.room, from: PresentationStore.alice, type: "m.reaction", content: #"{"m.relates_to":\#(relation)}"#, relatesTo: relation,
            session: &session, at: 1_700_000_200_000)
        let message = TestMessage("$message", in: Self.room, from: PresentationStore.bob, body: "lunch at noon?", at: 1_700_000_100_000)
        try await crypto.deliver(initial, room: Self.room, creator: alice, provenance: alice.direct)
        try await store.sync([message, reaction, Self.redaction("$removal", of: reaction, by: PresentationStore.alice, at: 1_700_000_300_000)])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let events = timeline.events
        await store.release()

        // Assert
        #expect(events == ["$message"])
    }

    /// An encrypted reaction this Mac first receives already removed (taken back while Fabric was closed, in history
    /// scrolled back to, before the room was joined) shows as a removed message: the server's copy keeps only its outer
    /// type, sender and time with an empty content, and its removal names only the event, so nothing says it was a
    /// reaction. Pinned, so a change of it is a decision.
    @Test func aReactionReceivedAlreadyRemovedShowsAsRemoved() async throws {
        // Arrange
        let store = try await Self.store()
        let message = TestMessage("$message", in: Self.room, from: PresentationStore.bob, body: "lunch at noon?", at: 1_700_000_100_000)
        let served = TestMessage("$reaction", in: Self.room, from: PresentationStore.alice, type: "m.room.encrypted", extra: "", content: "{}", at: 1_700_000_200_000)
        try await store.sync([message, served, Self.redaction("$removal", of: served, by: PresentationStore.alice, at: 1_700_000_300_000)])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let content = timeline.content(of: "$reaction")
        let events = timeline.events
        await store.release()

        // Assert
        #expect(events == ["$message", "$reaction"])
        guard case .redacted? = content else {
            Issue.record("the reaction received already removed does not show as removed: \(String(describing: content))")
            return
        }
    }

    /// The control: an encrypted message taken back still shows as removed, so the rule above hides only what changed
    /// another event.
    @Test func removedMessageStillShowsAsRemoved() async throws {
        // Arrange
        let store = try await Self.store()
        let crypto = PresentationCrypto(store: store)
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let message = try PresentationCrypto.encrypted(
            "$message", in: Self.room, from: PresentationStore.alice, type: "m.room.message", content: #"{"msgtype":"m.text","body":"oops"}"#,
            session: &session, at: 1_700_000_100_000)
        try await crypto.deliver(initial, room: Self.room, creator: alice, provenance: alice.direct)
        try await store.sync([message])
        try await crypto.decrypt([message], in: Self.room)
        let timeline = await TimelineProbe.open(store, room: Self.room)

        // Act
        try await store.sync([Self.redaction("$removal", of: message, by: PresentationStore.alice, at: 1_700_000_300_000)])
        await timeline.nextWindow()
        let content = timeline.content(of: "$message")
        await store.release()

        // Assert
        guard case .redacted? = content else {
            Issue.record("the removed message does not show as removed: \(String(describing: content))")
            return
        }
    }

    /// A store with the room joined by the account, Alice and Bob.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Removed", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }

    /// Bob's message (unless `sendMessage` is false) and `sender`'s encrypted reaction to it with `key`, stored and
    /// decrypted; the reaction.
    static func reacted(_ sender: UserId, as id: String, in store: PresentationStore, sendMessage: Bool = true) async throws -> TestMessage {
        let crypto = PresentationCrypto(store: store)
        let creator = try SessionCreator.of(sender, device: "REACTINGDEVICE")
        let initial = try Megolm.newOutbound()
        var session = initial
        let relation = #"{"rel_type":"m.annotation","event_id":"$message","key":"\#(key)"}"#
        let reaction = try PresentationCrypto.encrypted(
            id, in: room, from: sender, type: "m.reaction", content: #"{"m.relates_to":\#(relation)}"#, relatesTo: relation, session: &session,
            at: 1_700_000_200_000)
        try await crypto.deliver(initial, room: room, creator: creator, provenance: creator.direct)
        let message = TestMessage("$message", in: room, from: PresentationStore.bob, body: "lunch at noon?", at: 1_700_000_100_000)
        try await store.sync(sendMessage ? [message, reaction] : [reaction])
        try await crypto.decrypt([reaction], in: room)
        return reaction
    }

    /// `sender`'s redaction of `target`.
    static func redaction(_ id: String, of target: TestMessage, by sender: UserId, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: sender, type: "m.room.redaction", extra: #","redacts":"\#(target.id)""#, content: #"{"redacts":"\#(target.id)"}"#,
            at: timestamp)
    }

    /// The rows shown in every frame from now until the model applies its next window, the rows shown now first.
    static func framesUntilNextWindow(_ timeline: TimelineProbe) async -> [[String]] {
        let applied = timeline.model.statistics.applications
        var frames: [[String]] = []
        await timeline.frames.run {
            frames.append(timeline.events)
            return timeline.model.statistics.applications > applied
        }
        return frames
    }

    /// How many reactors a pill names; nil when it names none.
    static func namedCount(_ names: ReactorNames?) -> Int? {
        guard case .named(let labels)? = names else {
            return nil
        }
        return labels.count
    }

    /// The voters per answer of a poll row.
    static func votes(_ content: TimelineItemContent?) -> [Int]? {
        guard case .poll(let poll)? = content else {
            return nil
        }
        return poll.tally?.answers.map(\.voters)
    }

    /// The tables of the store's file in which some text or blob value holds `text`'s bytes, read on a plain connection.
    static func tablesHolding(_ text: String, in store: PresentationStore) throws -> [String] {
        let connection = try SQLiteConnection(path: store.store.paths.store.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let listing = try connection.prepareUncached("SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
        var tables: [String] = []
        while try listing.step() == .row {
            if case .text(let name) = listing.column(at: 0) {
                tables.append(name)
            }
        }
        let needle = Array(text.utf8)
        return try tables.filter { table in
            let rows = try connection.prepareUncached("SELECT * FROM \"\(table)\"")
            while try rows.step() == .row {
                for column in 0..<rows.columnCount {
                    switch rows.column(at: column) {
                    case .text(let value) where Self.holds(Array(value.utf8), needle): return true
                    case .blob(let value) where Self.holds(value, needle): return true
                    default: continue
                    }
                }
            }
            return false
        }
    }

    /// Whether `bytes` hold `needle`.
    static func holds(_ bytes: [UInt8], _ needle: [UInt8]) -> Bool {
        guard bytes.count >= needle.count else {
            return false
        }
        return (0...(bytes.count - needle.count)).contains { start in bytes[start..<(start + needle.count)].elementsEqual(needle) }
    }
}
