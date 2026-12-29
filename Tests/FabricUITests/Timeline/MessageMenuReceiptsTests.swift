import AppKit
import FabricAPI
import FabricCore
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// The More actions menu's last section (owner 2026-11-08): the delivery row on the account's own message and the Seen
/// by row on every stored message, with its list of who has read it.
@MainActor
@Suite(.scratchDirectory)
struct MessageMenuReceiptsTests {
    /// The account.
    static let me = try! UserId("@me:fabric.test")
    /// Another member.
    static let alice = try! UserId("@alice:fabric.test")

    /// Keep the receipt close to the last word and out of the scrollbar when a line is full.
    @Test func messageReceiptStaysInsideShortAndWrappedMessages() {
        let short = CGRect(x: 60, y: 40, width: 90, height: 22)
        let full = CGRect(x: 60, y: 70, width: 324, height: 22)
        let besideShort = MessageReceiptLayout.frame(beside: short, contentWidth: 400)
        let besideFull = MessageReceiptLayout.frame(beside: full, contentWidth: 400)
        #expect(besideShort.minX == short.maxX + 5)
        #expect(besideShort.maxY == short.maxY)
        #expect(besideFull.maxX < full.minX)
        #expect(besideFull.width == besideShort.width)
        #expect(besideFull.maxY == full.maxY)
    }

    @Test func fullWidthPicturesKeepTheReceiptBesideTheirBottomCorner() {
        let tile = CGRect(x: 60, y: 30, width: 324, height: 182)
        let receipt = MessageReceiptLayout.frame(beside: tile, contentWidth: 400)
        #expect(tile.minX - receipt.maxX == 5)
        #expect(receipt.maxY == tile.maxY)
        let firstLine = CGRect(x: tile.minX, y: 4, width: tile.width, height: 22)
        let early = MessageReceiptLayout.frame(beside: firstLine, contentWidth: 400)
        #expect(early.minX < TimelineRowMetrics.leadingInset)
    }

    /// No flash for fast sends, no lingering clock on acceptance, and no
    /// overlap when a long line has only enough room for the gutter clock.
    @Test func delayedTextUsesOnlyUnusedSpaceUntilTheServerAcceptsIt() throws {
        var echo = try TranscriptSendingTests.echoItem("queued", phase: .sending)
        #expect(SendingState.pendingText(echo) == nil)
        echo.pendingLook = .shown
        let status = try #require(SendingState.pendingText(echo))
        let short = CGRect(x: 60, y: 40, width: 90, height: 22)
        let full = CGRect(x: 60, y: 40, width: 324, height: 22)
        var wide = RowDrawing()
        wide.showPending(status, beside: short, width: 400, scale: .standard)
        var narrow = RowDrawing()
        narrow.showPending(status, beside: full, width: 400, scale: .standard)
        #expect(wide.lines.map(\.text) == [status])
        #expect(wide.marks.count == 1 && wide.marks.allSatisfy { $0.frame.minX > short.maxX })
        #expect(narrow.lines.isEmpty && narrow.marks.count == 1)
        #expect(narrow.marks.allSatisfy { $0.frame.maxX <= TimelineRowMetrics.leadingInset })
        var sent = try TranscriptSendingTests.echoItem("accepted", phase: .sent(EventId("$accepted")))
        sent.pendingLook = .shown
        #expect(SendingState.pendingText(sent) == nil)
        echo.media = .file
        #expect(SendingState.pendingText(echo) == nil)
    }

    /// The delivery row says where the account's message stands: "Delivered" and its server's time on a placed message
    /// (the row's time on the message's own day, the day and time on a later one),
    /// "Sending…" from an echo's first moment, its wait, "Delivered" once its server accepted it, and its failure words
    /// with the full reason under them; nothing on Alice's message or on the account's own removed message.
    @Test func deliveryRowSaysWhereTheAccountsMessageStands() throws {
        let limit = UserLimit(info: LimitInfo(text: "https://example.org/limits"), upgrade: .hard)
        let rows = [
            try Self.message("$mine", from: Self.me), try Self.message("$theirs", from: Self.alice), try Self.echo("quiet", phase: .sending),
            try Self.echo("keys", phase: .waiting(.keyShares)), try Self.echo("sent", phase: .sent(try EventId("$sent"))),
            try Self.echo("limit", phase: .failed(.userLimited(limit))),
            TimelineItem(id: .item(.event(try EventId("$removed"))), content: .redacted(try Self.header("$removed", from: Self.me))),
        ]

        let rowsShown = rows.map { MessageMenuReceipts.delivery(of: $0, times: Self.listsTimes, today: .unknown) }
        let sameDay = MessageMenuReceipts.delivery(of: rows[0], times: Self.listsTimes, today: .known(try DayStamp(year: 2023, month: 11, day: 14)))

        #expect(rowsShown.map { $0.map { Self.withoutIsolates($0.title) } } == [
            "Delivered " + Self.listsTimes.moment(of: ServerInstant(milliseconds: 1_700_000_000_000)), nil, "Sending…", "Waiting for encryption keys", "Delivered", "Not delivered · Limit reached", nil,
        ])
        #expect(rowsShown.map { $0?.symbol } == [.checkmark, nil, .clock, .clock, .checkmark, .exclamationmarkCircle, nil])
        #expect(rowsShown[5]?.detail.map(Self.withoutIsolates) == "You've reached a limit on your account at fabric.test.")
        #expect(rowsShown[0]?.detail == nil)
        #expect(sameDay.map { Self.withoutIsolates($0.title) } == "Delivered 9:00 AM")
    }

    /// The menu writes a day of this year as Slack does, without the year ("Delivered Nov 14 at 10:13 PM"), and the year
    /// only on a day of another year; an echo its server has accepted says when the timeline first showed it, the time
    /// alone on its own day, as its row does.
    @Test func menuTimesLeaveOutThisYearAndDateADeliveredEcho() throws {
        let times = Self.listsTimes
        let mine = try Self.message("$mine", from: Self.me)
        let thisYear = try DayStamp(year: 2023, month: 11, day: 20)
        let nextYear = try DayStamp(year: 2024, month: 1, day: 5)
        let sentDay = try DayStamp(year: 2023, month: 11, day: 14)
        var echo = OutgoingEchoItem(transaction: try TransactionId("sent"), kind: .message, body: UserText("Hi"), phase: .sent(try EventId("$sent")), queue: .finished)
        echo.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "10:13 PM")
        let sent = TimelineItem(id: .item(.outgoing(echo.transaction)), content: .outgoing(echo))

        let later = MessageMenuReceipts.delivery(of: mine, times: times, today: .known(thisYear)).map { Self.withoutIsolates($0.title) }
        let anotherYear = MessageMenuReceipts.delivery(of: mine, times: times, today: .known(nextYear)).map { Self.withoutIsolates($0.title) }
        let echoSameDay = MessageMenuReceipts.delivery(of: sent, times: times, today: .known(sentDay)).map { Self.withoutIsolates($0.title) }
        let echoLater = MessageMenuReceipts.delivery(of: sent, times: times, today: .known(thisYear)).map { Self.withoutIsolates($0.title) }

        let moment = Self.withoutIsolates(times.moment(of: ServerInstant(milliseconds: 1_700_000_000_000), inTheYearOf: thisYear))
        #expect(later == "Delivered " + moment)
        #expect(later?.contains("2023") == false && later?.contains("Nov 14") == true)
        #expect(anotherYear?.contains("2023") == true)
        #expect(echoSameDay == "Delivered 10:13 PM")
        #expect(echoLater == "Delivered " + moment)
    }

    /// The Seen by list reads newest first by the minute it shows, and people who read in the same minute in name order,
    /// whatever their receipts' milliseconds (the owner's report of 2026-11-23: 25, 21, 22, 23, 24, 18, 19, 20 for one
    /// minute); a reader whose receipt carried no time comes last.
    @Test func readersOfOneMinuteAreInNameOrder() throws {
        let minute: Int64 = 1_700_000_040_000
        func reader(_ number: Int, at milliseconds: Int64?) throws -> NamedReader {
            NamedReader(
                reader: MessageReader(user: try UserId("@reader\(number):example.org"), readAt: milliseconds.map(ServerInstant.init(milliseconds:))),
                name: .named(UserText("Reader \(number)")))
        }
        let read = [
            try reader(25, at: minute + 59_000), try reader(21, at: minute + 58_000), try reader(22, at: minute + 57_000),
            try reader(3, at: minute - 60_000), try reader(18, at: minute + 10_000), try reader(9, at: nil), try reader(2, at: minute + 1_000),
        ]

        let ordered = NamedReader.seenByOrder(read).map { $0.reader.user.rawValue }

        #expect(ordered == [
            "@reader2:example.org", "@reader18:example.org", "@reader21:example.org", "@reader22:example.org", "@reader25:example.org",
            "@reader3:example.org", "@reader9:example.org",
        ])
    }

    /// Over a real store, the menu of the account's message ends, after a separator, with "Delivered" and its time, not
    /// clickable, and "Seen by 2", whose list names Alice then Bob, newest receipt first, each with an avatar and their
    /// time, never the account; Alice's message has no delivery row and its "Seen by 1" names Bob alone, leaving her out
    /// as its sender. The thread card's ⋯ builds the same section.
    @Test func seenByListsWhoReadTheMessageNewestFirst() async throws {
        let store = try await ListsStore.make()
        let room = try RoomId("!seen:example.org")
        try await store.join(room, name: "Seen", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync([
            ListsMessage("$a1", in: room, body: "first", at: 1_700_000_100_000),
            ListsMessage("$m1", in: room, from: ListsStore.me, body: "mine", at: 1_700_000_101_000),
            ListsMessage("$a2", in: room, body: "later", at: 1_700_000_102_000),
        ])
        try await store.receipt(room, from: ListsStore.bob, at: "$m1", readAt: 1_700_000_300_000)
        try await store.receipt(room, from: ListsStore.alice, at: "$a2", readAt: 1_700_000_400_000)
        try await store.receipt(room, from: ListsStore.me, at: "$a2", readAt: 1_700_000_500_000)
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        let views = window.rowViews().values

        let mine = try #require(views.first { $0.item?.id == .item(.event(try EventId("$m1"))) }?.messageMenu())
        let theirs = try #require(views.first { $0.item?.id == .item(.event(try EventId("$a1"))) }?.messageMenu())
        let card = try #require(window.timeline.messageMenu(of: .item(.event(try EventId("$m1")))))
        await window.timeline.tasks.untilRunning(atMost: 0)

        let times = Self.listsTimes
        let sent = times.moment(of: ServerInstant(milliseconds: 1_700_000_101_000))
        let alice = times.moment(of: ServerInstant(milliseconds: 1_700_000_400_000))
        let bob = times.moment(of: ServerInstant(milliseconds: 1_700_000_300_000))
        let mineSection = Self.lastSection(of: mine)
        #expect(mineSection.map { Self.withoutIsolates($0.title) } == ["Delivered \(sent)", "Seen by 2"])
        #expect(mineSection.map(\.isEnabled) == [false, true])
        let list = try #require(mineSection.last?.submenu)
        #expect(list.items.map { Self.withoutIsolates($0.title) } == ["Alice\tby \(alice)", "Bob\t\(bob)"])
        #expect(list.items.allSatisfy { $0.image != nil && $0.isEnabled && $0.action != nil })
        #expect(list.items.first?.accessibilityLabel().map(Self.withoutIsolates) == "Alice, by \(alice)")
        #expect(Self.lastSection(of: theirs).map(\.title) == ["Seen by 1"])
        #expect(Self.lastSection(of: theirs).last?.submenu?.items.map { Self.withoutIsolates($0.title) } == ["Bob\tby \(bob)"])
        #expect(Self.lastSection(of: card).map(\.title) == mineSection.map(\.title))
        window.close()
        await store.release()
    }

    /// Choosing a person of the Seen by list opens that person's profile through the app, as a click on their name in a
    /// message does: choosing Bob, the second of the list, opens Bob's and nobody else's.
    @Test func choosingAPersonOfSeenByOpensTheirProfile() async throws {
        let store = try await ListsStore.make()
        let room = try RoomId("!chosen:example.org")
        try await store.join(room, name: "Chosen", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync([ListsMessage("$m1", in: room, from: ListsStore.me, body: "mine", at: 1_700_000_101_000)])
        try await store.receipt(room, from: ListsStore.bob, at: "$m1", readAt: 1_700_000_300_000)
        try await store.receipt(room, from: ListsStore.alice, at: "$m1", readAt: 1_700_000_400_000)
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        let menu = try #require(window.timeline.messageMenu(of: .item(.event(try EventId("$m1")))))
        await window.timeline.tasks.untilRunning(atMost: 0)
        let list = try #require(Self.lastSection(of: menu).last?.submenu)
        let bob = try #require(list.items.firstIndex { $0.title.hasPrefix("Bob\t") })

        list.performActionForItem(at: bob)

        #expect(bob == 1)
        #expect(window.actions.opened == [.mention(.user(ListsStore.bob))])
        window.close()
        await store.release()
    }

    @Test func aReaderIsIdentifiedEvenIfTheirNamesakeHasNotReadTheMessage() async throws {
        let store = try await ListsStore.make()
        let room = try RoomId("!art:example.org")
        let remote = try UserId("@alice:another.test")
        try await store.join(room, name: "Art", members: [ListsStore.alice, ListsStore.bob, remote])
        let lookup = MessageReadersReading(room: room, thread: .main, account: ListsStore.me, readers: store.readers)
        let when = ServerInstant(milliseconds: 1_700_000_400_000)
        let readers = try #require(await lookup.named([
            MessageReader(user: remote, readAt: when, atMessage: true), MessageReader(user: ListsStore.bob, readAt: when),
        ]))
        let times = Self.listsTimes
        let day = try times.dayStamp(of: when)
        let menu = MessageMenuReceipts.list(of: readers, times: times, today: .known(day), target: NSObject(), selector: #selector(NSObject.copy))
        #expect(menu.items.first?.subtitle == remote.rawValue)
        #expect(menu.items.first?.accessibilityLabel()?.contains(remote.rawValue) == true)
        #expect(menu.items.last?.subtitle == nil)
        #expect(Self.withoutIsolates(menu.items[0].title) == "Alice\tat \(times.time(of: when))")
        await store.release()
    }

    /// The list names at most 20 people, newest first, then offers "Show All 23", which can be chosen and carries what
    /// opens the Seen by sheet (owner R4: it used to be "and 3 more", a row that led nowhere).
    @Test func seenByNamesTwentyThenOffersShowAll() throws {
        let readers = try (0..<23).map { index in
            NamedReader(
                reader: MessageReader(user: try UserId("@r\(index):fabric.test"), readAt: ServerInstant(milliseconds: 1_700_000_100_000)),
                name: .named(UserText("Reader \(index)")))
        }

        let target = NSObject()
        let showAll = SeenByShowAll(event: try EventId("$m1"), sender: nil, action: #selector(NSObject.copy), target: target)
        let list = MessageMenuReceipts.list(
            of: readers, times: Self.listsTimes, today: .unknown, target: target, selector: #selector(NSObject.copy), showAll: showAll)

        #expect(list.items.count == 22)
        #expect(list.items.prefix(20).allSatisfy { $0.isEnabled })
        #expect(list.items.first?.title.hasPrefix("Reader 0\t") == true)
        #expect(try checked(20, of: list.items, "the Seen by list's items").isSeparatorItem)
        #expect(Self.withoutIsolates(list.items.last?.title ?? "") == "Show All 23")
        #expect(list.items.last?.isEnabled == true && list.items.last?.action == #selector(NSObject.copy))
        #expect(list.items.last?.representedObject as? SeenByShowAll === showAll)
    }

    /// While the read runs the row says "Seen by", not clickable; nobody having read the message makes it "Not seen
    /// yet", still not clickable and with no list; a store that cannot say takes the row out, and with it the section's
    /// separator when no delivery row stands before it.
    @Test func seenByWaitsThenSaysNotSeenYetOrLeavesTheMenu() throws {
        let mine = NSMenu()
        mine.addItem(NSMenuItem(title: "Copy", action: nil, keyEquivalent: ""))
        let theirs = NSMenu()
        theirs.addItem(NSMenuItem(title: "Copy", action: nil, keyEquivalent: ""))
        let day = TranscriptToday.known(try DayStamp(year: 2023, month: 11, day: 14))
        let mineSection = try #require(MessageMenuReceipts.append(to: mine, item: try Self.message("$mine", from: Self.me), times: Self.listsTimes, today: day))
        let theirsSection = try #require(MessageMenuReceipts.append(to: theirs, item: try Self.message("$theirs", from: Self.alice), times: Self.listsTimes, today: day))
        let reading = (mine.items.last?.title, mine.items.last?.isEnabled)

        mineSection.fill(.readers([]), times: Self.listsTimes, today: .unknown, target: NSObject(), selector: #selector(NSObject.copy))
        theirsSection.fill(.unknown, times: Self.listsTimes, today: .unknown, target: NSObject(), selector: #selector(NSObject.copy))

        #expect(reading.0 == "Seen by" && reading.1 == false)
        #expect(mine.items.map(\.title).map(Self.withoutIsolates) == ["Copy", "", "Delivered 9:00 AM", "Not seen yet"])
        #expect(mine.items.last?.isEnabled == false && mine.items.last?.submenu == nil)
        #expect(theirs.items.map(\.title) == ["Copy"])
    }

    /// A failed snapshot leaves the same disabled receipt row at the same menu position.
    @Test func failedReceiptReadLeavesAnUnavailableRow() async throws {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Copy", action: nil, keyEquivalent: ""))
        let item = try Self.message("$receipt:example.org", from: Self.alice)
        let section = try #require(MessageMenuReceipts.append(to: menu, item: item, times: Self.listsTimes, today: .unknown))
        let original = try #require(section.seenBy)
        let position = menu.index(of: original)
        let reader = MessageReadersReading(room: try RoomId("!room:example.org"), thread: .main, account: Self.me, readers: BusyReceiptReader())
        let event = try #require(MessageMenuReceipts.seenEvent(of: item))

        section.fill(await reader.readers(of: event), times: Self.listsTimes, today: .unknown, target: NSObject(), selector: #selector(NSObject.copy))

        #expect(section.seenBy === original && menu.index(of: original) == position)
        #expect(original.title == "Read receipts unavailable" && !original.isEnabled && original.submenu == nil)
    }

    /// The receipt read cannot obtain a store snapshot.
    nonisolated private struct BusyReceiptReader: SnapshotReading {
        /// Reports a transient failure on the first read without running the body.
        func read<Value: Sendable>(
            _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
        ) async throws(StoreFailure) -> Versioned<Value> {
            throw .busy
        }
    }

    /// The section's separator shows only after a visible item, so a menu never starts with one: on a message on its
    /// way whose menu has nothing else to show (its one item hidden), the separator is hidden and the delivery row leads;
    /// after a visible item it shows. A store that cannot say who read the account's own message takes out Seen by
    /// alone, keeping the separator and the delivery row.
    @Test func separatorShowsOnlyAfterVisibleItemsAndStaysWithTheDeliveryRow() throws {
        let quiet = NSMenu()
        let hidden = NSMenuItem(title: "Copy", action: nil, keyEquivalent: "")
        hidden.isHidden = true
        quiet.addItem(hidden)
        let mine = NSMenu()
        mine.addItem(NSMenuItem(title: "Copy", action: nil, keyEquivalent: ""))
        let day = TranscriptToday.known(try DayStamp(year: 2023, month: 11, day: 14))

        MessageMenuReceipts.append(to: quiet, item: try Self.echo("going", phase: .sending), times: Self.listsTimes, today: day)
        let mineSection = try #require(MessageMenuReceipts.append(to: mine, item: try Self.message("$mine", from: Self.me), times: Self.listsTimes, today: day))
        mineSection.fill(.unknown, times: Self.listsTimes, today: day, target: NSObject(), selector: #selector(NSObject.copy))

        #expect(quiet.items.map(\.isSeparatorItem) == [false, true, false])
        #expect(try checked(1, of: quiet.items, "the message menu").isHidden)
        #expect(quiet.items.first { !$0.isHidden }?.title == "Sending…")
        #expect(mine.items.map(\.isSeparatorItem) == [false, true, false])
        #expect(try !checked(1, of: mine.items, "the message menu").isHidden)
        #expect(mine.items.map(\.title).map(Self.withoutIsolates) == ["Copy", "", "Delivered 9:00 AM"])
        #expect(mineSection.seenBy == nil)
    }

    /// The items of `menu` after its last separator.
    static func lastSection(of menu: NSMenu) -> [NSMenuItem] {
        guard let separator = menu.items.lastIndex(where: \.isSeparatorItem) else {
            return []
        }
        return Array(menu.items[(separator + 1)...])
    }

    /// The formatter `TimelineWindow`'s models write times in: UTC, `en_US_POSIX`.
    static var listsTimes: TimeFormatter {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// A text message of `event` from `sender` at 9:00 AM.
    static func message(_ event: String, from sender: UserId) throws -> TimelineItem {
        let item = MessageItem(
            header: try header(event, from: sender), style: .text, document: RichContent.document(plainBody: "text"),
            mentions: DocumentMentions(users: [], room: .absent), reply: .none, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(item.header.event)), content: .message(item))
    }

    /// The header of `event` from `sender` at 9:00 AM.
    static func header(_ event: String, from sender: UserId) throws -> EventHeader {
        EventHeader(
            event: try EventId(event), sender: sender, senderLabel: .named(UserText(sender == me ? "Me" : "Alice")), authorship: sender == me ? .own : .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
    }

    /// An own echo of transaction `id` in `phase`, with the account's label, on its first moment.
    static func echo(_ id: String, phase: OutgoingPhase) throws -> TimelineItem {
        let item = OutgoingEchoItem(transaction: try TransactionId(id), kind: .message, body: UserText("Hi"), phase: phase, queue: .waiting)
        return TimelineItem(id: .item(.outgoing(item.transaction)), content: .outgoing(item), placement: RowPlacement(ownSender: OwnSender(user: me, label: .named(UserText("Me")))))
    }

    /// `text` without the bidirectional isolates the strings put around names and times.
    static func withoutIsolates(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }
}
