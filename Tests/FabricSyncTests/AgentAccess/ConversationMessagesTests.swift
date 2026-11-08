import FabricCore
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Testing

/// The messages agent access reads (agent access 15.4, 4.10): `ConversationMessages` over a store whose rooms the
/// tests place events in. A window reads only its own room's rows, whatever event or cursor it is given; a page never
/// crosses a gap; `after` pages forward from the oldest, `around` opens an event's context; membership changes read as
/// the change they make; an encrypted reaction whose key is missing is no message.
@Suite(.scratchDirectory)
struct ConversationMessagesTests {
    /// The other room of the confinement test.
    static let other = try! RoomId("!other:example.org")

    /// An event of another room, as `around` or as the cursor of one of its windows (the middle of its three messages),
    /// reads nothing of that room through this room's messages: the event is not placed here, and the cursor reads no
    /// rows before or after it (the breach: the focus was found by event alone, so another room's messages came back
    /// labelled as this room).
    @Test func aWindowNeverReadsAnotherRoom() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        try await harness.join(Self.other)
        try await Self.place(SendHarness.room, [UnreadEvent.message("$here", body: "here")], edges: try UnreadEdges.first(), in: harness)
        try await Self.place(
            Self.other, (1...3).map { UnreadEvent.message("$there-\($0)", body: "secret") }, edges: try UnreadEdges.first(), in: harness)
        let here = Self.messages(SendHarness.room, harness)
        let there = try #require(try await Self.messages(Self.other, harness).window(.latest, limit: 2, events: false))
        let cursor = try #require(there.olderCursor)

        // Act
        let around = try await here.window(.around(try EventId("$there-1")), limit: 10, events: false)
        let before = try await here.window(.before(cursor), limit: 10, events: false)
        let after = try await here.window(.after(cursor), limit: 10, events: false)
        let own = try await here.window(.around(try EventId("$here")), limit: 10, events: false)

        // Assert
        #expect(around == nil)
        #expect(before?.messages.map(\.id) == [])
        #expect(after?.messages.map(\.id) == [])
        #expect(own?.messages.map(\.id) == [try EventId("$here")])
    }

    /// After a limited sync the main sequence is m1, a gap, m2, m3: the latest three messages are m2 and m3 with
    /// `older: loading`, never m1 as if the three were contiguous; the page before m2 is empty, still loading, and
    /// keeps its place at m2; a page after m1 is empty with `newer: more` and keeps its place at m1.
    @Test func aPageStopsAtAGap() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        try await Self.place(SendHarness.room, [UnreadEvent.message("$m1")], edges: try UnreadEdges.first(), in: harness)
        try await Self.place(
            SendHarness.room, [UnreadEvent.message("$m2"), UnreadEvent.message("$m3")],
            edges: try UnreadEdges.next(since: 1, limit: 2, limited: .limited, prevBatch: 1), in: harness)
        let messages = Self.messages(SendHarness.room, harness)

        // Act
        let latest = try #require(try await messages.window(.latest, limit: 3, events: false))
        let gapSide = try #require(latest.olderCursor)
        let older = try #require(try await messages.window(.before(gapSide), limit: 3, events: false))
        let first = try #require(try await messages.window(.around(try EventId("$m1")), limit: 1, events: false))
        let beforeGap = try #require(first.newerCursor)
        let forward = try #require(try await messages.window(.after(beforeGap), limit: 3, events: false))

        // Assert
        #expect(latest.messages.map(\.id) == [try EventId("$m2"), try EventId("$m3")])
        #expect(latest.older == .loading)
        #expect(latest.newer == .latest)
        #expect(older.messages.isEmpty)
        #expect(older.older == .loading)
        #expect(older.olderCursor == latest.olderCursor)
        #expect(first.messages.map(\.id) == [try EventId("$m1")])
        #expect(forward.messages.isEmpty)
        #expect(forward.newer == .more)
        #expect(forward.newerCursor == first.newerCursor)
    }

    /// Five messages: a page after the first holds the next two with `newer: more`, the page after it the last two with
    /// `newer: latest`, and nothing is lost or repeated; a page around the third holds the second to the fourth.
    @Test func afterPagesForwardAndAroundOpensTheContext() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let ids = try (1...5).map { try EventId("$m\($0)") }
        try await Self.place(SendHarness.room, ids.map { UnreadEvent.message($0.rawValue) }, edges: try UnreadEdges.first(), in: harness)
        let messages = Self.messages(SendHarness.room, harness)
        let start = try #require(try await messages.window(.around(ids[0]), limit: 1, events: false))
        let afterFirst = try #require(start.newerCursor)

        // Act
        let second = try #require(try await messages.window(.after(afterFirst), limit: 2, events: false))
        let afterThird = try #require(second.newerCursor)
        let third = try #require(try await messages.window(.after(afterThird), limit: 5, events: false))
        let around = try #require(try await messages.window(.around(ids[2]), limit: 3, events: false))

        // Assert
        #expect(second.messages.map(\.id) == Array(ids[1...2]))
        #expect(second.newer == .more)
        #expect(third.messages.map(\.id) == Array(ids[3...4]))
        #expect(third.newer == .latest)
        #expect(around.messages.map(\.id) == Array(ids[1...3]))
        #expect(around.older == .more)
        #expect(around.newer == .more)
    }

    /// With membership changes included, each member event reads as the change it makes against the content it
    /// replaced: a join after a join is a display name or avatar change, a leave after a ban an unban, a leave another
    /// member made a removal; a join after a join that changes nothing is not shown.
    @Test func memberEventsReadAsTheChangeTheyMake() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let ann = "@ann:example.org"
        let bob = UnreadFixture.bob
        let events = [
            Self.member("$joined", ann, by: try UserId(ann), #"{"membership":"join","displayname":"Ann"}"#, previous: nil),
            Self.member("$renamed", ann, by: try UserId(ann), #"{"membership":"join","displayname":"Annie"}"#, previous: #"{"membership":"join","displayname":"Ann"}"#),
            Self.member("$photo", ann, by: try UserId(ann), #"{"membership":"join","displayname":"Annie","avatar_url":"mxc:\/\/a\/b"}"#, previous: #"{"membership":"join","displayname":"Annie"}"#),
            Self.member("$same", ann, by: try UserId(ann), #"{"membership":"join","displayname":"Annie"}"#, previous: #"{"membership":"join","displayname":"Annie"}"#),
            Self.member("$removed", ann, by: bob, #"{"membership":"leave"}"#, previous: #"{"membership":"join","displayname":"Annie"}"#),
            Self.member("$banned", ann, by: bob, #"{"membership":"ban"}"#, previous: #"{"membership":"leave"}"#),
            Self.member("$unbanned", ann, by: bob, #"{"membership":"leave"}"#, previous: #"{"membership":"ban"}"#),
        ]
        try await Self.place(SendHarness.room, events, edges: try UnreadEdges.first(), in: harness)

        // Act
        let window = try #require(try await Self.messages(SendHarness.room, harness).window(.latest, limit: 20, events: true))

        // Assert
        #expect(window.messages.map(\.id.rawValue) == ["$joined", "$renamed", "$photo", "$removed", "$banned", "$unbanned"])
        #expect(
            window.messages.map(\.text) == [
                "\(ann) joined", "\(ann) changed their display name to Annie", "\(ann) changed their avatar", "\(ann) was removed", "\(ann) was banned",
                "\(ann) was unbanned",
            ].map(UserText.init))
        #expect(window.messages.allSatisfy { $0.kind == .event })
    }

    /// An encrypted reaction whose key has not arrived (its cleartext relation is an annotation) is no message, while
    /// an encrypted message waiting for its key is one, with `pending` and no text.
    @Test func anEncryptedReactionWithoutItsKeyIsNoMessage() async throws {
        // Arrange
        let harness = try await SendHarness.make(projections: .relationsAndSummaries, binding: .bound)
        let reaction = UnreadEvent(
            id: try EventId("$sealed-like"), sender: UnreadFixture.alice, type: "m.room.encrypted", stateKey: nil,
            content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AAAA","session_id":"s1","sender_key":"k","device_id":"D","m.relates_to":{"rel_type":"m.annotation","event_id":"$m1","key":"+1"}}"#)
        try await Self.place(SendHarness.room, [UnreadEvent.message("$m1"), UnreadEvent.encrypted("$sealed"), reaction], edges: try UnreadEdges.first(), in: harness)

        // Act
        let window = try #require(try await Self.messages(SendHarness.room, harness).window(.latest, limit: 10, events: false))

        // Assert
        #expect(window.messages.map(\.id) == [try EventId("$m1"), try EventId("$sealed")])
        #expect(window.messages.last?.decryption == .pending)
        #expect(window.messages.last?.text == nil)
    }

    /// The messages of `room` in `harness`'s store, every room shown.
    static func messages(_ room: RoomId, _ harness: SendHarness) -> ConversationMessages {
        ConversationMessages(scope: AccountReadScope(account: harness.schema.store.account, readers: harness.readers, migrations: .empty, rooms: .everyRoom), room: VisibleRoom(resolvedByGrant: room))
    }

    /// `sender`'s member event for `target` with `content`, replacing `previous`.
    static func member(_ id: String, _ target: String, by sender: UserId, _ content: String, previous: String?) -> UnreadEvent {
        UnreadEvent(
            id: try! EventId(id), sender: sender, type: "m.room.member", stateKey: target, content: content,
            unsigned: previous.map { #"{"prev_content":\#($0)}"# })
    }

    /// Merges `events` at `room`'s live end as one sync batch with `edges`.
    static func place(_ room: RoomId, _ events: [UnreadEvent], edges: SyncTimelineEdges, in harness: SendHarness) async throws {
        let batch = try ServerOrderedBatch(room: room, events: events.map(\.batchEvent), arrival: .liveSync, edges: .sync(edges))
        try await harness.write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                _ = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
            }
        }
    }
}
