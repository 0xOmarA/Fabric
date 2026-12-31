import AppKit
import FabricComponents
import FabricCore
import FabricE2EE
import FabricRichText
import FabricSync
import FabricTestSearch
import FabricTestViews
import FabricTextLayout
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// The owner's report of 2026-11-24: on the results page three cards showed a time and no day, and a fourth was drawn
/// another way (the date at the card's right edge, a smaller folded excerpt, another name style and picture). Every
/// result is now one card with its date beside the sender's name. Each test names the mistake it fails on.
@MainActor
@Suite
struct SearchResultCardTests {
    /// Mistake: any card of the page drawn by another design than the others (its picture, name or date in another
    /// place or size, its text in another type), or any card's date without its day ("12:22 PM"), on a page of
    /// results from today, yesterday, earlier this year and another year, a long one that folds, a reply in a thread, a
    /// direct message, one with inline code and a link, and two this Mac does not hold.
    @Test func everyResultIsOneCardWithItsDayAndTimeBesideTheName() async throws {
        let page = try Self.page()
        let watch = SearchPageRedrawTests.PassWatch()
        page.textLaidOut = { watch.passed() }

        page.model.search("pricing")
        await SearchPageViewTests.until { page.model.items.count == Self.held.count && page.cards.count == Self.dates.count }
        page.refresh()
        let rested = await watch.restOrLoop(page, limit: 20)
        page.view.layoutSubtreeIfNeeded()
        page.cards.forEach { $0.layoutSubtreeIfNeeded() }
        let heads = page.cards.map(Self.head(of:))
        let first = try #require(heads.first)
        let bodyFont = try #require(first.textFont)

        #expect(rested)
        #expect(page.cards.count == Self.dates.count)
        #expect(page.cards.allSatisfy { $0.drawsRow }, "every card draws its message with the one row")
        for (card, head) in zip(page.cards, heads) {
            let event = card.result.record.event.rawValue
            #expect(head.avatar == first.avatar, "\(event): the picture's place and size")
            #expect(head.name?.minX == first.name?.minX && head.name?.minY == first.name?.minY && head.name?.height == first.name?.height, "\(event)")
            #expect(head.date?.minY == first.date?.minY && head.date?.height == first.date?.height, "\(event): the date's line")
            #expect(head.date.map { date in head.name.map { date.minX > $0.maxX } ?? false } == true, "\(event): on the name's line, after it")
            #expect(head.textFont == bodyFont, "\(event): the body type outside search highlights")
            if event == "$yesterday" {
                let match = try #require(card.row.textView.text?.attributedString.displayRuns.first)
                #expect(match.text == "pricing" && match.font?.fontName == "Lato-Semibold")
                #expect(match.font?.pointSize == bodyFont.pointSize)
            }
            #expect(head.messageTop == first.messageTop, "\(event): the message's place in the card")
            #expect(Self.plain(head.dateText) == Self.dates[event], "\(event): \(head.dateText)")
            #expect(head.help == card.fullDate && card.fullDate.contains(","), "\(event): the help tag gives the full date")
            #expect(card.spoken.contains(card.fullDate), "\(event): VoiceOver reads the full date")
        }
    }

    /// A121: the same results were drawn as a denser card (the name on the context line, smaller name and body type,
    /// a shorter card) once the window was widened to 1,680 or narrowed to 760, and as the full card again at 1,180.
    /// Mistake: any width drawing a card's picture, name line, text type (its first line's ascent) or message top
    /// otherwise than at 1,180.
    @Test func everyWidthDrawsTheSameCard() async throws {
        let page = try Self.page()
        let watch = SearchPageRedrawTests.PassWatch()
        page.textLaidOut = { watch.passed() }
        page.model.search("pricing")
        await SearchPageViewTests.until { page.model.items.count == Self.held.count && page.cards.count == Self.dates.count }
        var looks: [Double: [String: Look]] = [:]

        for width in [1_180.0, 1_680.0, 760.0, 1_180.0] {
            page.view.frame = CGRect(x: 0, y: 0, width: width, height: 4_000)
            page.refresh()
            _ = await watch.restOrLoop(page, limit: 20)
            page.view.layoutSubtreeIfNeeded()
            page.cards.forEach { $0.layoutSubtreeIfNeeded() }
            looks[width] = Dictionary(uniqueKeysWithValues: page.cards.map { card in
                let head = Self.head(of: card)
                return (card.result.record.event.rawValue, Look(
                    drawsRow: card.drawsRow, avatar: head.avatar?.size, nameHeight: head.name?.height, nameTop: head.name?.minY,
                    textAscent: card.row.textView.text?.lines.first?.metrics.ascent, messageTop: head.messageTop))
            })
        }

        let reference = try #require(looks[1_180])
        #expect(reference.count == Self.dates.count && reference.values.allSatisfy { $0.drawsRow && $0.avatar != nil && $0.textAscent != nil }, "\(reference)")
        for width in [1_680.0, 760.0] {
            #expect(looks[width] == reference, "\(width): \(String(describing: looks[width])) against \(reference)")
        }
    }

    @Test func directResultKeepsThePersonsNameBesideTheDateInTheReadingColumn() async throws {
        let page = try Self.page()
        page.view.frame.size.width = 600
        page.model.search("pricing")
        await SearchPageViewTests.until { page.model.items.count == Self.held.count && page.cards.count == Self.dates.count }
        page.refresh()
        page.view.layoutSubtreeIfNeeded()
        let card = try #require(page.cards.first { $0.result.record.event.rawValue == "$direct" })
        card.layoutSubtreeIfNeeded()
        let name = try #require(card.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("Ben Okafor") })
        let frame = name.frame
        card.hovered = true
        card.layoutSubtreeIfNeeded()
        #expect(name.frame == frame && frame.width >= name.fittingSize.width)
        #expect(frame.maxX < card.shownDate.frame.minX)
        #expect(card.spoken.contains("Direct message with"))
    }

    @Test func matchingRoomNamesStayDistinctThroughThreadsAndWidthChanges() async throws {
        let page = try Self.page(sameName: true)
        let watch = SearchPageRedrawTests.PassWatch()
        page.textLaidOut = { watch.passed() }
        page.model.search("pricing")
        await SearchPageViewTests.until { page.model.items.count == Self.held.count && page.cards.count == Self.dates.count }
        for width in [1_000.0, 420.0, 1_000.0] {
            page.view.frame.size.width = width
            page.refresh()
            _ = await watch.restOrLoop(page, limit: 20)
            page.view.layoutSubtreeIfNeeded()
            for (event, suffix) in [("$today", "!room0"), ("$june", "!room1"), ("$reply", "!room1")] {
                let card = try #require(page.cards.first { $0.result.record.event.rawValue == event })
                card.layoutSubtreeIfNeeded()
                let label = try #require(card.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.contains(suffix) })
                #expect(card.accessibilityLabel()?.contains(suffix + ":example.org") == true)
                #expect(label.frame.width > 0 && card.bounds.contains(label.frame))
                #expect(!label.frame.intersects(card.shownDate.frame))
                if width > 500 { #expect(label.stringValue.contains("Annual report")) }
            }
        }
    }

    /// The context must fit between the warning badge and the date even in the narrower window.
    @Test func roomContextClearsTheSenderSecurityBadge() async throws {
        let page = try Self.page()
        let watch = SearchPageRedrawTests.PassWatch()
        page.textLaidOut = { watch.passed() }

        page.model.search("pricing")
        await SearchPageViewTests.until { page.model.items.count == Self.held.count }

        for width in [1_000.0, 760.0] {
            page.view.frame.size.width = width
            page.refresh()
            _ = await watch.restOrLoop(page, limit: 20)
            page.view.layoutSubtreeIfNeeded()
            for event in ["$today", "$june", "$reply"] {
                let card = try #require(page.cards.first { $0.result.record.event.rawValue == event })
                card.layoutSubtreeIfNeeded()
                let shield = try #require(card.row.drawnMarks.first {
                    switch $0.shape {
                    case .symbol(.exclamationmarkShield, _, _, _), .symbol(.shieldSlash, _, _, _): true
                    default: false
                    }
                })
                let warning = card.row.drawnLines.first { $0.style == .failure }
                let badgeEnd = card.row.convert(shield.frame.union(warning?.frame ?? shield.frame), to: card).maxX
                let glyph = try #require(card.subviews.compactMap { $0 as? NSImageView }.first { !$0.isHidden })
                let context = try #require(card.subviews.compactMap { $0 as? NSTextField }.first {
                    $0.stringValue == SearchWords.contextShown(card.result.context)
                })
                let lead = card.subviews.compactMap { $0 as? NSTextField }.first {
                    !$0.isHidden && $0.stringValue == SearchWords.contextLead(card.result.context)
                }
                #expect((lead?.frame.minX ?? glyph.frame.minX) >= badgeEnd, "\(event), width \(width)")
                #expect(context.frame.minX >= glyph.frame.maxX, "\(event), width \(width)")
                #expect(context.frame.maxX < card.shownDate.frame.minX, "\(event), width \(width)")
            }
        }
    }

    /// What a card's head looks like, apart from its width.
    struct Look: Equatable {
        /// Whether the conversation's row draws it.
        let drawsRow: Bool
        /// The picture's size.
        let avatar: CGSize?
        /// The name line's height.
        let nameHeight: CGFloat?
        /// The name line's top in the card.
        let nameTop: CGFloat?
        /// The ascent of the text's first line, which its type sets.
        let textAscent: Double?
        /// The message's top in the card.
        let messageTop: CGFloat
    }

    /// Mistake: a long result drawn whole or cut without Show More; its first lines shown when its match lies below
    /// them; Show More over the text instead of after its last line or under it, as Slack's follows the text where it
    /// fits; Show More taking more than the press's own frame or moving the card's head; or a short result offering
    /// Show More.
    @Test func aLongResultFoldsAroundItsMatchAndUnfoldsInPlace() async throws {
        let page = try Self.page()
        let watch = SearchPageRedrawTests.PassWatch()
        page.textLaidOut = { watch.passed() }
        page.model.search("pricing")
        await SearchPageViewTests.until { page.model.items.count == Self.held.count && page.cards.count == Self.dates.count }
        page.refresh()
        _ = await watch.restOrLoop(page, limit: 20)
        page.view.layoutSubtreeIfNeeded()
        let long = try #require(page.cards.first { $0.result.record.event.rawValue == "$long" })
        let short = try #require(page.cards.first { $0.result.record.event.rawValue == "$today" })
        long.layoutSubtreeIfNeeded()
        let before = Self.head(of: long)
        let foldedHeight = long.frame.height
        let shown = long.row.textView.text
        let shownLines = shown?.lines.count ?? 0
        let mark = shown.map { ($0.attributedString.string as NSString).range(of: "pricing", options: .backwards).location } ?? NSNotFound
        let markShown = shown?.lines.contains { $0.range.utf16Range.contains(mark) } ?? false
        let lastLine = long.row.textView.lineFrames.last.map { long.convert($0, from: long.row.textView) }
        let foldClearOfText = long.foldFrame.map { fold in
            fold.minY >= long.messageFrame.maxY || lastLine.map { fold.minX >= $0.maxX && fold.midY > $0.minY && fold.midY < $0.maxY } == true
        } ?? false

        long.showWhole()
        long.layoutSubtreeIfNeeded()
        let after = Self.head(of: long)

        #expect(long.whole && !long.folded && long.foldFrame == nil)
        #expect(shownLines == SearchPageMetrics.bodyLines)
        #expect(markShown, "the folded card shows the line its match is on")
        #expect(foldClearOfText)
        #expect(long.frame.height > foldedHeight, "unfolded in the same layout pass")
        #expect(after.avatar == before.avatar && after.name == before.name && after.date == before.date)
        #expect((long.row.textView.text?.lines.count ?? 0) > SearchPageMetrics.bodyLines)
        #expect(!short.folded && short.foldFrame == nil)
    }

    /// Mistake: a date without its day, the old excerpt's form for today (the time alone), or a time that ignores the
    /// system's 24 hour setting.
    @Test func theDateSaysTheDayAndFollowsTheHourSetting() throws {
        let now = try #require(Self.calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let english = TimeFormatter(calendar: Self.calendar, locale: Locale(identifier: "en_US"))
        let hours24 = TimeFormatter(calendar: Self.calendar, locale: Locale(identifier: "en_US@hours=h23"))
        let today = now.addingTimeInterval(-38 * 60)

        let twelve = SearchPageWords.cardTime(today, now: now, style: RelativeTimeStyle(formatter: english), formatter: english)
        let twentyFour = SearchPageWords.cardTime(today, now: now, style: RelativeTimeStyle(formatter: hours24), formatter: hours24)

        #expect(Self.plain(twelve) == "Today at 11:22\u{202F}AM")
        #expect(Self.plain(twentyFour) == "Today at 11:22")
    }

    /// Mistake: a result this Mac does not hold drawn with the default avatar where its sender has a photo (LEAD-2): its
    /// card is drawn from its record alone, which named the sender but not their photo, and a page of such results
    /// alone asked for no picture at all. Checked beside held results and on a page that holds none.
    @Test(arguments: [false, true])
    func aResultThisMacDoesNotHoldShowsItsSendersPhoto(noneHeld: Bool) async throws {
        let avatars = try DeliveringAvatars()
        let held: Set<String> = noneHeld ? [] : Self.held
        let page = try Self.page(people: TimelinePeoplePhotos(source: avatars), held: held)
        let watch = SearchPageRedrawTests.PassWatch()
        page.textLaidOut = { watch.passed() }

        page.model.search("pricing")
        await SearchPageViewTests.until { if case .shown = page.model.state { page.model.items.count == held.count } else { false } }
        page.refresh()
        _ = await watch.restOrLoop(page, limit: 20)
        page.view.layoutSubtreeIfNeeded()
        page.cards.forEach { $0.layoutSubtreeIfNeeded() }
        let ava = page.cards.filter { !held.contains($0.result.record.event.rawValue) && $0.result.record.sender.rawValue == "@ava:example.org" }
        let shown = ava.map { ($0.result.record.event.rawValue, $0.row.avatarContent) }

        #expect(ava.count == (noneHeld ? 7 : 2))
        #expect(avatars.asked.map(\.uri.rawValue).contains(Self.avaPhoto), "\(avatars.asked)")
        for (event, avatar) in shown {
            #expect(avatar == .photo(avatars.image), "\(event): \(String(describing: avatar))")
        }
    }

    // MARK: Support

    /// What a card's head shows, in the card's coordinates.
    struct Head {
        /// The sender's picture.
        let avatar: NSRect?
        /// The sender's name.
        let name: NSRect?
        /// The date beside it.
        let date: NSRect?
        /// The date's words.
        let dateText: String
        /// The date's help tag.
        let help: String?
        /// The font of ordinary body text. A matching word can begin the message in semibold.
        let textFont: NSFont?
        /// The message's top.
        let messageTop: CGFloat
    }

    /// The head of `card`.
    static func head(of card: SearchPageCardView) -> Head {
        let row = card.row
        let place = { (rect: NSRect?) in rect.map { row.convert($0, to: card) } }
        let name = row.drawnLines.first { $0.style == .sender }
        let date = card.shownDate
        let text = row.textView.text?.attributedString
        let font = text?.displayRuns.first { $0.text != "pricing" }?.font
        return Head(
            avatar: place(row.avatarFrame), name: place(name?.frame), date: date.words.isEmpty ? nil : date.frame, dateText: date.words, help: date.help,
            textFont: font, messageTop: card.messageFrame.minY)
    }

    /// `text` without the isolation marks the strings put around inserted values.
    static func plain(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// UTC.
    static var calendar: Calendar {
        SearchPageViewTests.calendar
    }

    /// The date each result's card says, today being 16 November 2026 at noon, UTC.
    static let dates: [String: String] = [
        "$today": "Today at 11:22\u{202F}AM", "$yesterday": "Yesterday at 8:45\u{202F}AM", "$june": "Jun 15th at 5:51\u{202F}PM",
        "$lastyear": "Jun 15th, 2025 at 5:51\u{202F}PM", "$long": "Nov 2nd at 9:00\u{202F}AM", "$reply": "Nov 10th at 3:05\u{202F}PM",
        "$direct": "Nov 12th at 1:30\u{202F}PM", "$code": "Oct 1st at 10:00\u{202F}AM",
    ]

    /// The results this Mac holds; the others are drawn from their records alone.
    nonisolated static let held: Set<String> = ["$today", "$june", "$long", "$reply", "$direct", "$code"]

    /// Ava's photo.
    static let avaPhoto = "mxc:" + "//example.org/ava"

    /// A page over the seeded set, drawing with the window's text layout and `people`'s pictures, laid out 1,000 by 4,000
    /// so every card is laid out at once. Ava has a photo when the page has pictures.
    static func page(people pictures: TimelinePeoplePhotos? = nil, held: Set<String> = held, sameName: Bool = false) throws -> SearchResultsPageController {
        let calendar = Self.calendar
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let me = try UserId("@ava:example.org")
        let ben = try UserId("@ben:example.org")
        let rooms = try (0..<3).map { index in
            SampleSearchRoom(
                room: try RoomId("!room\(index):example.org"), name: sameName && index < 2 ? "Annual report" : "room-\(index)",
                alias: "room-\(index)", face: index == 2 ? .person(ben) : .room,
                anyoneMayJoin: false, members: index == 2 ? 2 : 3, encrypted: false)
        }
        let at = { (year: Int, month: Int, day: Int, hour: Int, minute: Int) in
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)) ?? today
        }
        let filler = Array(repeating: "The quarterly review covers every region, the sales scripts and the support macros.", count: 14)
            .joined(separator: " ")
        let root = try EventId("$root")
        let messages = try [
            ("$today", 0, at(2026, 11, 16, 11, 22), "Quarterly pricing review is done.", ThreadSelection.main),
            ("$yesterday", 0, at(2026, 11, 15, 8, 45), "pricing for the north region", .main),
            ("$june", 1, at(2026, 6, 15, 17, 51), "The pricing deck is ready.", .main),
            ("$lastyear", 1, at(2025, 6, 15, 17, 51), "Old pricing notes from the offsite.", .main),
            ("$long", 0, at(2026, 11, 2, 9, 0), "\(filler) The new pricing starts in September.", .main),
            ("$reply", 1, at(2026, 11, 10, 15, 5), "Agreed on the pricing for renewals.", .thread(root: root)),
            ("$direct", 2, at(2026, 11, 12, 13, 30), "Can you check the pricing sheet?", .main),
            ("$code", 0, at(2026, 10, 1, 10, 0), "Run make pricing and see the plan", .main),
        ].map { event, room, sent, text, thread in
            SampleSearchMessage(event: try EventId(event), room: rooms[room].room, sender: room == 2 ? ben : me, sent: sent, text: text, thread: thread)
        }
        let photo = try pictures.map { _ in try MxcUri(Self.avaPhoto) }
        let people = [SampleSearchPerson(user: me, name: "Ava Chen", photo: photo), SampleSearchPerson(user: ben, name: "Ben Okafor")]
        let corpus = SearchPageFixture(people: people, rooms: rooms, messages: messages)
        let model = SearchPageModel(source: corpus, today: { today }, calendar: calendar)
        model.itemReader = HeldRows(held: held)
        let page = SearchResultsPageController(model: model)
        page.locale = Locale(identifier: "en_US")
        let layout = TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .transcript(textSize: .standard, appearance: .light))
        page.messageRows = SearchPageRows(
            account: try AccountKey(String(repeating: "a", count: 32)), textLayout: layout, media: TimelineMediaInterest(source: SearchPageRedrawTests.NoMedia()),
            people: pictures, locale: Locale(identifier: "en_US"))
        page.view.frame = CGRect(x: 0, y: 0, width: 1_000, height: 4_000)
        return page
    }

    /// Reads the held results as their conversations classify them: plain text, and the code result's formatted body
    /// with its inline code and its link.
    struct HeldRows: SearchMessageItemReading {
        /// The results this Mac holds.
        let held: Set<String>

        /// The held results' rows.
        func items(of records: [SearchPageRecord]) async -> [EventId: SearchMessageItem] {
            var items: [EventId: SearchMessageItem] = [:]
            for record in records where held.contains(record.event.rawValue) {
                let authenticity: AuthenticityMark = switch record.event.rawValue {
                case "$today", "$reply": .decrypted(.notCrossSigned)
                case "$june": .sentInClear(.message)
                default: .notEncrypted
                }
                let header = EventHeader(
                    event: record.event, sender: record.sender, senderLabel: .named(UserText(record.event.rawValue == "$direct" ? "Ben Okafor" : "Ava Chen")),
                    authorship: .others, timestamp: ServerInstant(milliseconds: Int64(record.sent.timeIntervalSince1970 * 1_000)), time: "9:00 AM",
                    edit: .unedited, reactions: [], thread: .none, authenticity: authenticity)
                let document =
                    record.event.rawValue == "$code"
                    ? RichContent.document(html: #"Run <code>make pricing</code> and see <a href="https://example.com/plan">the plan</a>"#)
                    : RichContent.document(plainBody: record.text)
                let message = MessageItem(
                    header: header, style: .text, document: document, mentions: DocumentMentions(users: [], room: .absent), reply: .none,
                    mentionsOfYou: .unmentioned)
                items[record.event] = SearchMessageItem(row: TimelineItem(id: .item(.event(record.event)), content: .message(message)), mentionedNames: [:])
            }
            return items
        }
    }
}
