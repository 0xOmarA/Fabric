import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// A page of older history placed in a room (DC 11.4): one lying wholly at or before the read position of every
/// event's own scope changes no count and is not counted again; every other page is. In each case the stored rows,
/// their counts and their certainty included, equal a full recount of the room before and after the page
/// (`auditMatches`, the projection audit), and the counts are the ones the history gives.
@Suite(.scratchDirectory)
struct HistoryPageCountsTests {
    /// The room every test uses.
    static let room = try! RoomId("!history:example.org")

    /// A room read to its newest message, with a gap before its first: three older messages, one a mention, placed in
    /// that gap change nothing; the counts stay exactly zero.
    @Test func aPageWhollyBeforeThePositionLeavesTheCountsAlone() async throws {
        // Arrange
        let fixture = try await Self.readToTheNewest()
        let before = try await fixture.mainCounts(Self.room)
        let auditedBefore = try await fixture.auditMatches(Self.room)

        // Act
        try await fixture.settledPage(Self.room, with: [.message("$p1"), .mention("$p2"), .message("$p3")])
        let after = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(auditedBefore)
        #expect(before == ScopeCounts(unread: .exact(0), notify: .exact(0), highlight: .exact(0)))
        #expect(after == before)
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// The page holds the event the own receipt names, so it straddles the position: the events before it are read,
    /// the one after it and the newest message count, exactly, since the page closed the gap.
    @Test func aPageStraddlingThePositionCountsWhatFollowsIt() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$a1")], edges: try UnreadEdges.first())
        try await fixture.sync(Self.room, [.message("$b1")], edges: try UnreadEdges.next(since: 1, limit: 1, limited: .limited, prevBatch: 4))
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$g2"))
        let before = try await fixture.mainCounts(Self.room)
        let auditedBefore = try await fixture.auditMatches(Self.room)

        // Act
        try await fixture.settledPage(Self.room, with: [.message("$g1"), .message("$g2"), .mention("$g3")])
        let after = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(auditedBefore)
        #expect(before.unread.value == 2)
        #expect(after == ScopeCounts(unread: .exact(2), notify: .exact(2), highlight: .exact(1)))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A room with no read position yet (no own receipt and no own join placed): every event is unread, the page's too.
    @Test func aPageInARoomWithNoReadPositionCounts() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.next(since: 0, limit: 1, limited: .limited, prevBatch: 0))
        let before = try await fixture.mainCounts(Self.room)
        let auditedBefore = try await fixture.auditMatches(Self.room)

        // Act
        try await fixture.settledPage(Self.room, with: [.message("$p1"), .message("$p2")])
        let after = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(auditedBefore)
        #expect(before.unread.value == 1)
        #expect(after.unread == .exact(3))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// The thread's own position lies below main's: an unthreaded receipt at the root, then a `main` receipt at the
    /// newest message. A page between the two holding a reply in the thread is before main's position but after the
    /// thread's: the thread counts it.
    @Test func aPageBeforeMainsPositionButAfterAThreadsCountsInTheThread() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let root = try EventId("$root")
        try await fixture.sync(Self.room, [.message("$a1"), .message(root.rawValue)], edges: try UnreadEdges.first())
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: root)
        try await fixture.sync(Self.room, [.message("$b1")], edges: try UnreadEdges.next(since: 2, limit: 1, limited: .limited, prevBatch: 4))
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$b1"), thread: .main)
        let auditedBefore = try await fixture.auditMatches(Self.room)

        // Act
        try await fixture.settledPage(Self.room, with: [.threadReply("$t1", root: root)])
        let after = try await fixture.counts(Self.room)
        let rootNid = try await fixture.nid(root)

        // Assert
        #expect(auditedBefore)
        guard case .counted(let counts) = after else {
            Issue.record("the room has no counts")
            return
        }
        #expect(counts.main.unread == .exact(0))
        #expect(counts.threads[rootNid]?.unread == .exact(1))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A page that redacts, edits or replies to a message after the read position. Such an event is newer than the
    /// message it relates to, so the page lies after the position too and the room is counted again. The page goes
    /// through the settlement the app's page exchange runs, so the redaction is applied; the counts are exact once
    /// the page closed the gap and equal a full recount.
    @Test(arguments: [RelatedKind.redaction, .edit, .reply])
    func aPageRelatingToAMessageAfterThePositionMatchesARecount(_ kind: RelatedKind) async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        let target = try EventId("$late")
        try await fixture.sync(Self.room, [.message("$a1")], edges: try UnreadEdges.first())
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$a1"))
        try await fixture.sync(Self.room, [.message(target.rawValue)], edges: try UnreadEdges.next(since: 1, limit: 20))
        try await fixture.sync(Self.room, [.message("$b1")], edges: try UnreadEdges.next(since: 2, limit: 1, limited: .limited, prevBatch: 5))
        let before = try await fixture.mainCounts(Self.room)

        // Act
        try await fixture.settledPage(Self.room, with: [kind.event(to: target)])
        let counted = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(before.unread.value == 2)
        #expect(counted.unread == .exact(kind.unreadAfterThePage))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// The count is a lower bound because a gap after the position hides what it holds. A page into an older gap, before
    /// the position, leaves that bound and its gap as they were; a page into the hiding gap makes the count exact, its
    /// mention counted as a highlight.
    @Test func aGapsUncertaintyStaysUntilAPageClosesThatGap() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.next(since: 0, limit: 1, limited: .limited, prevBatch: 0))
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m1"))
        let limited = try await fixture.sync(
            Self.room, [.message("$m2")], edges: try UnreadEdges.next(since: 1, limit: 1, limited: .limited, prevBatch: 3))
        let hiding = try #require(limited.gapsPlaced.first?.gap)
        let before = try await fixture.mainCounts(Self.room)

        // Act
        try await fixture.settledPage(Self.room, with: [.message("$old1"), .mention("$old2")])
        let afterOlder = try await fixture.mainCounts(Self.room)
        let auditedAfterOlder = try await fixture.auditMatches(Self.room)
        try await fixture.settledPage(Self.room, with: [.mention("$hidden")])
        let afterHiding = try await fixture.mainCounts(Self.room)

        // Assert
        #expect(before.unread == .atLeast(1, UnreadUncertainty(causes: [.gap(hiding)])))
        #expect(afterOlder == before)
        #expect(auditedAfterOlder)
        #expect(afterHiding == ScopeCounts(unread: .exact(2), notify: .exact(2), highlight: .exact(1)))
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A room the person marked unread by hand keeps the mark through a page before the position.
    @Test func aRoomMarkedUnreadKeepsItsMarkThroughAPage() async throws {
        // Arrange
        let fixture = try await Self.readToTheNewest()
        try await fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        let before = try await fixture.counts(Self.room)

        // Act
        try await fixture.settledPage(Self.room, with: [.message("$p1")])
        let after = try await fixture.counts(Self.room)

        // Assert
        guard case .counted(let counted) = after, case .counted(let earlier) = before else {
            Issue.record("the room has no counts")
            return
        }
        #expect(earlier.markedUnread == .yes)
        #expect(counted == earlier)
        #expect(try await fixture.auditMatches(Self.room))
    }

    /// A joined room whose first batch was limited (a gap before `$m1`) and which the account read to `$m3`.
    static func readToTheNewest() async throws -> UnreadFixture {
        let fixture = try await UnreadFixture.make()
        try await fixture.join(Self.room)
        try await fixture.sync(
            Self.room, [.message("$m1"), .message("$m2"), .message("$m3")], edges: try UnreadEdges.next(since: 0, limit: 3, limited: .limited, prevBatch: 0))
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m3"))
        return fixture
    }
}

/// How a page's event relates to a message after the read position.
enum RelatedKind: Sendable, CustomStringConvertible {
    /// It redacts it.
    case redaction
    /// It edits it (`m.replace`).
    case edit
    /// It replies to it.
    case reply

    /// The event, from Alice, relating to `target`.
    func event(to target: EventId) -> UnreadEvent {
        switch self {
        case .redaction:
            UnreadEvent(id: try! EventId("$rel"), sender: UnreadFixture.alice, type: "m.room.redaction", stateKey: nil, content: #"{"redacts":"\#(target.rawValue)"}"#)
        case .edit:
            UnreadEvent(
                id: try! EventId("$rel"), sender: UnreadFixture.alice, type: "m.room.message", stateKey: nil,
                content: #"{"msgtype":"m.text","body":"* fixed","m.new_content":{"msgtype":"m.text","body":"fixed"},"m.relates_to":{"rel_type":"m.replace","event_id":"\#(target.rawValue)"}}"#)
        case .reply:
            UnreadEvent(
                id: try! EventId("$rel"), sender: UnreadFixture.alice, type: "m.room.message", stateKey: nil,
                content: #"{"msgtype":"m.text","body":"re","m.relates_to":{"m.in_reply_to":{"event_id":"\#(target.rawValue)"}}}"#)
        }
    }

    /// The room's unread messages once the page is placed after `$late` and before `$b1`: a redaction takes `$late`
    /// out of the count, an edit is not a message of its own, and a reply is one.
    var unreadAfterThePage: Int {
        switch self {
        case .redaction: 1
        case .edit: 2
        case .reply: 3
        }
    }

    var description: String {
        switch self {
        case .redaction: "redaction"
        case .edit: "edit"
        case .reply: "reply"
        }
    }
}
