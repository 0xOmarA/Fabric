import FabricCore
import FabricE2EE
import FabricRichText
import FabricStore
import FabricSync
import Foundation
import Testing

@testable import FabricPresentation

/// How the transcript groups messages into runs (DESIGN C40, 3.8.1): one sender's messages less than 300 s apart share
/// one name row and avatar; another sender, a divider, a system row, a rich reply and a shielded message start a new
/// one; the newest own message reserves the status line (C48).
struct TranscriptRunsTests {
    /// The account.
    static let me = try! UserId("@me:fabric.test")
    /// Another member.
    static let alice = try! UserId("@alice:fabric.test")
    /// A third member.
    static let bob = try! UserId("@bob:fabric.test")

    /// Consecutive messages of one sender group while each follows the previous by less than 300 s; the message 300 s
    /// after its predecessor, and one from someone else, start runs of their own.
    @Test func runsGroupWithinTheRunInterval() throws {
        let rows = [
            try Self.message("$1", from: Self.alice, at: 0),
            try Self.message("$2", from: Self.alice, at: 299),
            try Self.message("$3", from: Self.alice, at: 599),
            try Self.message("$4", from: Self.bob, at: 600),
            try Self.message("$5", from: Self.alice, at: 601),
        ]

        let placed = TranscriptRuns.placed(rows)

        #expect(placed.map(\.placement.run) == [.first, .continuation, .first, .first, .first])
    }

    /// Two messages of one sender stored with times at opposite ends of `Int64` (a hostile server's, kept by a store
    /// written before times were bounded where they are decoded) start runs of their own; their distance does not trap.
    @Test func timesAtOppositeEndsOfTheRangeNeitherTrapNorJoinARun() throws {
        let rows = try [Int64.min, Int64.max, Int64.min].enumerated().map { index, milliseconds in
            let header = EventHeader(
                event: try EventId("$far\(index)"), sender: Self.alice, senderLabel: .named(UserText("Them")), authorship: .others,
                timestamp: ServerInstant(milliseconds: milliseconds), time: "09:00", edit: .unedited, reactions: [], thread: .none,
                authenticity: .notEncrypted)
            let item = MessageItem(
                header: header, style: .text, document: RichContent.document(plainBody: "text"),
                mentions: DocumentMentions(users: [], room: .absent), reply: .none, mentionsOfYou: .unmentioned)
            return TimelineItem(id: .item(.event(header.event)), content: .message(item))
        }

        let placed = TranscriptRuns.placed(rows)

        #expect(placed.map(\.placement.run) == [.first, .first, .first])
    }

    /// A row that is not a message (a day divider, the New line, a system row) breaks the run around it.
    @Test func dividersAndSystemRowsBreakARun() throws {
        let header = try Self.header("$2", from: Self.alice, at: 20)
        let rows = [
            try Self.message("$1", from: Self.alice, at: 0),
            TimelineItem(id: .readMarker, content: .readMarker),
            try Self.message("$3", from: Self.alice, at: 30),
            TimelineItem(id: .item(.event(header.event)), content: .redacted(header)),
            try Self.message("$4", from: Self.alice, at: 40),
            try Self.message("$5", from: Self.alice, at: 50),
        ]

        let placed = TranscriptRuns.placed(rows)

        #expect(placed.map(\.placement.run) == [.first, .first, .first, .first, .first, .continuation])
    }

    /// In a run of three whose second message draws the authenticity shield, the second starts a run so the shield has
    /// the name row's badge slot, and the third continues the second's run.
    @Test func shieldedMessageStartsARun() throws {
        let rows = [
            try Self.message("$1", from: Self.alice, at: 0),
            try Self.message("$2", from: Self.alice, at: 10, authenticity: .decrypted(.identitylessDevice)),
            try Self.message("$3", from: Self.alice, at: 20),
        ]

        let placed = TranscriptRuns.placed(rows)

        #expect(placed.map(\.placement.run) == [.first, .first, .continuation])
    }

    /// A message that is a rich reply starts a run, since its reply context sits in the name row.
    @Test func richReplyStartsARun() throws {
        let quoted = try EventId("$1")
        let rows = [
            try Self.message("$1", from: Self.alice, at: 0),
            try Self.message("$2", from: Self.alice, at: 10, reply: .to(ReplyQuote(event: quoted, target: .missing(.fetching)))),
        ]

        let placed = TranscriptRuns.placed(rows)

        #expect(placed.map(\.placement.run) == [.first, .first])
    }

    /// An echo after the account's placed messages takes the account's label from the newest of them and starts its own
    /// run after another person's message.
    @Test func echoTakesTheAccountsLabelFromItsPlacedMessage() throws {
        let placedRows = [
            try Self.message("$1", from: Self.me, at: 0),
            try Self.message("$2", from: Self.alice, at: 10),
            try Self.message("$3", from: Self.me, at: 20),
            try Self.message("$4", from: Self.alice, at: 30),
        ]
        let echo = TimelineItem(
            id: .item(.outgoing(try TransactionId("t1"))),
            content: .outgoing(OutgoingEchoItem(transaction: try TransactionId("t1"), kind: .message, body: UserText("Hi"), phase: .sending, queue: .waiting)))

        let withEcho = TranscriptRuns.placed(placedRows + [echo])

        #expect(withEcho.dropLast().allSatisfy { $0.placement.ownSender == nil })
        #expect(withEcho.last?.placement.ownSender == OwnSender(user: Self.me, label: .named(UserText("Me"))))
        #expect(withEcho.last?.placement.run == .first)
    }

    /// An echo runs by its stamp, the instant the timeline first showed it: 60 s after the account's message it continues
    /// that run, 400 s after it starts one (as its placed event will), a second echo 10 s later continues the first,
    /// and an echo without a stamp starts a run rather than hiding its name row under any message above it.
    @Test func echoRunsByTheInstantItWasFirstShown() throws {
        let mine = try Self.message("$1", from: Self.me, at: 0)

        let soon = TranscriptRuns.placed([mine, try Self.echo("t1", at: 60)])
        let later = TranscriptRuns.placed([mine, try Self.echo("t1", at: 400), try Self.echo("t2", at: 410)])
        let unstamped = TranscriptRuns.placed([mine, try Self.echo("t1", at: nil)])

        #expect(soon.map(\.placement.run) == [.first, .continuation])
        #expect(later.map(\.placement.run) == [.first, .first, .continuation])
        #expect(unstamped.map(\.placement.run) == [.first, .first])
    }

    @Test func theFirstServerReceiptCanFollowTheNextLocalSend() throws {
        let received = try Self.message("$1", from: Self.me, at: 310)
        let next = try Self.echo("t2", at: 309)
        let early = try Self.echo("t3", at: 10)
        let other = try Self.message("$4", from: Self.alice, at: 310)
        let older = try Self.message("$5", from: Self.me, at: 309)

        #expect(TranscriptRuns.placed([received, next]).last?.placement.run == .continuation)
        #expect(TranscriptRuns.placed([received, early]).last?.placement.run == .first)
        #expect(TranscriptRuns.placed([received, older]).last?.placement.run == .first)
        #expect(TranscriptRuns.placed([other, next]).last?.placement.run == .first)
    }

    /// The account's label the caller gives names the echoes, whatever the list's own messages say.
    @Test func callersLabelNamesTheEchoes() throws {
        let rows = [try Self.message("$1", from: Self.me, at: 0), try Self.message("$2", from: Self.alice, at: 10), try Self.echo("t1", at: 20)]
        let own = OwnSender(user: Self.me, label: .named(UserText("Noor")))

        let placed = TranscriptRuns.placed(rows, own: own)

        #expect(placed.last?.placement.ownSender == own)
    }

    @Test func theFirstPendingTextAfterADeliveredLineKeepsItsStatus() throws {
        let first = try Self.message("$1", from: Self.me, at: 0)
        let pair = try (1...2).map { index -> TimelineItem in
            let id = try TransactionId("wait\(index)")
            var send = OutgoingEchoItem(transaction: id, kind: .message, body: UserText("Hi"), phase: .queued, queue: .waiting)
            send.pendingLook = .shown
            send.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_001_000), time: "09:00")
            return TimelineItem(id: .item(.outgoing(id)), content: .outgoing(send))
        }
        let rows = TranscriptRuns.placed([first] + pair)
        #expect(rows.map(\.placement.followsPendingText) == [false, false, true])
        #expect(TranscriptRuns.placed([first, pair[1]]).last?.placement.followsPendingText == false)
    }

    /// An echo of transaction `id` stamped `seconds` after the fixed instant, or unstamped.
    static func echo(_ id: String, at seconds: Int64?) throws -> TimelineItem {
        let transaction = try TransactionId(id)
        var item = OutgoingEchoItem(transaction: transaction, kind: .message, body: UserText("Hi"), phase: .sending, queue: .waiting)
        item.stamp = seconds.map { EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000 + $0 * 1_000), time: "09:00") }
        return TimelineItem(id: .item(.outgoing(transaction)), content: .outgoing(item))
    }

    /// A text message of `event` from `sender`, `seconds` after a fixed instant.
    static func message(
        _ event: String, from sender: UserId, at seconds: Int64, authenticity: AuthenticityMark = .notEncrypted, reply: ReplyMark = .none
    ) throws -> TimelineItem {
        let header = try header(event, from: sender, at: seconds, authenticity: authenticity)
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "text"), mentions: DocumentMentions(users: [], room: .absent),
            reply: reply, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(header.event)), content: .message(item))
    }

    /// The header of `event` from `sender`, `seconds` after a fixed instant.
    static func header(_ event: String, from sender: UserId, at seconds: Int64, authenticity: AuthenticityMark = .notEncrypted) throws -> EventHeader {
        EventHeader(
            event: try EventId(event), sender: sender, senderLabel: .named(UserText(sender == me ? "Me" : "Them")), authorship: sender == me ? .own : .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000 + seconds * 1_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: authenticity)
    }
}
