import AppKit
import FabricComponents
import FabricCore
import FabricRichText
import FabricStore
import FabricStrings
import FabricSync
import FabricWork
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// The transcript's rows as Slack draws them (DESIGN C40, C41, C45, 3.12): the avatar and name row of a run's first
/// row, a continuation's gutter time, mentions of you, the day divider's words, nothing under a sent or read message and
/// the failure line under a failed one.
@MainActor
struct TranscriptRowTests {
    /// The account.
    static let me = try! UserId("@me:fabric.test")
    /// Another member.
    static let alice = try! UserId("@alice:fabric.test")
    /// The locale the words are checked in.
    static let locale = Locale(identifier: "en_US")

    /// The live row uses the selected sender and timestamp sizes and reserves room for both in a narrow column.
    @Test func largeTranscriptHeadersKeepTheirSharedBaselineAndReserveTimeWidth() throws {
        let item = try Self.message("$large-header", from: Self.alice, at: 0)
        let scale = TranscriptScale.size30
        let width: CGFloat = 344
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: width)
        let handler = SendingRowHandler()
        let row = TimelineRowView()

        let measurement = TimelineRowMetrics.measure(of: item, textHeight: 44, textWidth: textWidth, scale: scale)
        row.configure(
            TimelineRowConfiguration(
                item: item, prepared: nil, textHeight: 44, image: nil, context: Self.context(), handler: handler,
                previewScale: scale, columnWidth: textWidth, measurement: measurement))
        row.frame = CGRect(x: 0, y: 0, width: width, height: measurement.height)
        row.layoutSubtreeIfNeeded()

        let name = try #require(row.drawnLines.first { $0.style == .sender })
        let time = try #require(row.drawnLines.first { $0.style == .secondary })
        let bodyTop = row.textView.frame.minY + TimelineRowMetrics.runBottom
        #expect(name.font.pointSize == 30)
        #expect(time.font.pointSize == 24)
        #expect(time.frame.minX >= name.frame.maxX + 6)
        #expect(time.frame.maxX <= TimelineRowMetrics.textLeading + textWidth)
        #expect(abs((name.frame.minY + name.font.ascender) - (time.frame.minY + time.font.ascender)) < 0.01)
        #expect(name.frame.maxY <= bodyTop)
        #expect(measurement.height >= bodyTop + 44)
    }

    /// A room can have two members called Sam. The narrow thread must keep their
    /// identities distinct without moving text when the relative date changes.
    @Test(arguments: TranscriptScale.allCases)
    func threadHeadersKeepNamesAndHandlesReadable(_ scale: TranscriptScale) throws {
        let root = try EventId("$root")
        let context = TimelineRowContext(
            backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Self.locale,
            thread: .thread(root: root), today: ThreadTimeLabelTests.today)
        let width: CGFloat = 320
        let column = TimelineRowMetrics.textWidth(inTableOf: width)
        for account in ["@sam.r:example.org", "@sam.v:example.org"] {
            let user = try UserId(account)
            var header = EventHeader(
                event: try EventId("$reply"), sender: user, senderLabel: .named(UserText("Sam Rivera")), authorship: .others,
                timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM", edit: .unedited, reactions: [], thread: .none,
                authenticity: .notEncrypted)
            header.day = try DayStamp(year: 2026, month: 12, day: 4)
            header.senderAside = .userId(user)
            let message = MessageItem(
                header: header, style: .text, document: RichContent.document(plainBody: "The other cover"), mentions: DocumentMentions(users: [], room: .absent),
                reply: .none, mentionsOfYou: .unmentioned)
            let item = TimelineItem(id: .item(.event(header.event)), content: .message(message))
            let top = TimelineRowMetrics.contentTop(of: item, textWidth: column, scale: scale)
            let drawing = TimelineRowLines.drawing(for: item, width: width, height: top + 60, context: context, reveal: .resting, scale: scale)
            let sender = try #require(drawing.lines.first { $0.style == .sender })
            let handle = try #require(drawing.lines.first { $0.text == account })
            let time = try #require(drawing.time)
            #expect(sender.text == "Sam Rivera")
            #expect(!time.frame.intersects(sender.frame) && !time.frame.intersects(handle.frame))
            #expect(handle.frame.maxY <= top && time.frame.maxX <= width - TimelineRowMetrics.trailingInset)
            let spoken = TimelineRowDescription(item: item, context: context).label
            #expect(spoken.contains(account) && spoken.contains("Yesterday"))
        }
    }

    /// A mention of you takes no tint and no mark in the name row, as Slack's rows draw none: a highlighted message
    /// with no pill of the user stays in its sender's run, and VoiceOver says it mentions you; one with the pill says
    /// nothing more. The open thread root alone keeps its yellow tint.
    @Test func mentionsOfYouDrawNothingAndABareOneIsSpoken() throws {
        let pill = try Self.message("$1", from: Self.alice, at: 0, mentions: MentionsOfYou(pills: .naming(Self.me), highlight: .highlighted))
        let bare = try Self.message("$5", from: Self.alice, at: 0, mentions: MentionsOfYou(pills: .none, highlight: .highlighted))
        let earlier = try Self.message("$6", from: Self.alice, at: -30)

        let drawings = [pill, bare].map { row in
            TimelineRowLines.drawing(for: row, width: 900, height: 60, context: Self.context(), reveal: .resting)
        }
        let root = TimelineRowLines.drawing(for: pill, width: 900, height: 60, context: Self.context(), reveal: .resting, thread: .openBeside)
        let runs = TranscriptRuns.placed([earlier, bare]).map(\.placement.run)
        let spoken = [pill, bare].map { TimelineRowDescription(item: $0, context: Self.context()).label }

        #expect(drawings.allSatisfy { $0.marks.compactMap(Self.fill).isEmpty })
        #expect(root.marks.compactMap(Self.fill) == [.threadRootTint])
        #expect(runs == [.first, .continuation])
        #expect(!spoken[0].contains("mentions you") && spoken[1].hasSuffix("mentions you"), "\(spoken)")
    }

    /// The day divider says "Today" and "Yesterday" from the current day, the weekday, month and day within its year,
    /// and the month, day and year before it, the day an ordinal as Slack writes it; without a known day it keeps the
    /// full date.
    @Test func dayDividersFollowTheRules() throws {
        let today = TranscriptToday.known(try DayStamp(year: 2026, month: 10, day: 28))
        let days = [(2026, 10, 28), (2026, 10, 27), (2026, 10, 26), (2025, 10, 26), (2026, 1, 1)]

        let labels = try days.map { year, month, day in
            DayDividerLabel.text(of: DaySeparatorItem(day: try DayStamp(year: year, month: month, day: day), text: "full"), today: today, locale: Self.locale)
        }
        let unknown = DayDividerLabel.text(
            of: DaySeparatorItem(day: try DayStamp(year: 2026, month: 10, day: 28), text: "Wednesday, October 28, 2026"), today: .unknown, locale: Self.locale)
        let newYear = DayDividerLabel.text(
            of: DaySeparatorItem(day: try DayStamp(year: 2025, month: 12, day: 31), text: "full"), today: .known(try DayStamp(year: 2026, month: 1, day: 1)),
            locale: Self.locale)

        #expect(labels == ["Today", "Yesterday", "Monday, October 26th", "October 26th, 2025", "Thursday, January 1st"])
        #expect(unknown == "Wednesday, October 28, 2026")
        #expect(newYear == "Yesterday")
    }

    /// On a Mac whose calendar is Persian or Buddhist, the formatter stamps each day in that calendar's time zone and
    /// the divider names it in that calendar: the real month, day, weekday and year, "Yesterday" for the day before,
    /// and the year only when the day lies in an earlier year of the user's calendar. Today is November 8, 2026 (Aban 17,
    /// 1405; or January 5, 2026, Dey 15, 1404), and the days are November 7 and 6, March 1, 2026 and December 20, 2025.
    @Test func dayDividersNameDaysInTheUsersCalendar() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let instants: [Int64] = [1_794_052_800_000, 1_793_966_400_000, 1_772_366_400_000, 1_766_232_000_000]
        func labels(_ identifier: Calendar.Identifier, _ localeName: String, now: Int64, of days: [Int64]) throws -> [String] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = utc
            let locale = Locale(identifier: localeName)
            let formatter = TimeFormatter(calendar: calendar, locale: locale)
            let today = TranscriptToday.known(try formatter.dayStamp(of: ServerInstant(milliseconds: now)))
            return try days.map { milliseconds in
                let separator = DaySeparatorItem(day: try formatter.dayStamp(of: ServerInstant(milliseconds: milliseconds)), text: "full")
                return DayDividerLabel.text(of: separator, today: today, locale: locale)
            }
        }

        let persian = try labels(.persian, "en_US@calendar=persian", now: 1_794_139_200_000, of: instants)
        let persianNewYear = try labels(.persian, "en_US@calendar=persian", now: 1_767_614_400_000, of: [1_766_232_000_000])
        let buddhist = try labels(.buddhist, "en_US@calendar=buddhist", now: 1_794_139_200_000, of: instants)

        #expect(persian == ["Yesterday", "Friday, Aban 15", "Esfand 10, 1404 AP", "Azar 29, 1404 AP"])
        #expect(persianNewYear == ["Saturday, Azar 29"])
        #expect(buddhist == ["Yesterday", "Friday, November 6", "Sunday, March 1", "December 20, 2568 BE"])
    }

    /// A sent or read message shows nothing under it, as in Slack (owner 2026-11-08): the account's newest placed message
    /// draws only its name row and is as tall as the same message from Alice; a message its server accepted that is not
    /// placed yet, and one still sending after its first 2 s, draw only their name row too and are no taller.
    @Test func sentAndReadMessagesShowNothingUnderThem() throws {
        let mine = TranscriptRuns.placed([try Self.message("$0", from: Self.alice, at: -10), try Self.message("$1", from: Self.me, at: 0)])[1]
        let theirs = try Self.message("$2", from: Self.alice, at: 0)
        let accepted = try Self.echo("sent", phase: .sent(try EventId("$sent")), at: 0)
        let sending = try Self.echo("sending", phase: .sending, at: 0)
        let rows = [mine, theirs, accepted, sending]

        let heights = rows.map { TimelineRowMetrics.height(of: $0, textHeight: 22.5, textWidth: 600) }
        let words = zip(rows, heights).map { row, height in
            TimelineRowLines.drawing(for: row, width: 900, height: height, context: Self.context(), reveal: .resting).lines.map(\.style)
        }

        #expect(heights == [53, 53, 53, 53])
        #expect(words.allSatisfy { $0 == [.sender, .secondary] }, "\(words)")
    }

    /// The typing line names one or two people typing, says "Several people are typing…" for three or more, and hides
    /// while nobody types.
    @Test func typingBubbleAppearsWhenAnotherUserTypes() throws {
        let line = TypingLineView(frame: NSRect(x: 0, y: 0, width: 300, height: 18))
        let members = try ["Ben Ortiz", "Ava Chen", "Maya Lindqvist"].enumerated().map { index, name in
            TypingMember(user: try UserId("@t\(index):fabric.test"), name: .named(UserText(name)))
        }

        let shown = (0...3).map { count -> (String?, Bool) in
            line.show(Array(members.prefix(count)))
            return (line.text.map(Self.withoutIsolates), line.isHidden)
        }

        #expect(shown.map(\.0) == [nil, "Ben Ortiz is typing…", "Ben Ortiz and Ava Chen are typing…", "Several people are typing…"])
        #expect(shown.map(\.1) == [true, false, false, false])
    }

    /// Only actionable waits draw a muted status, with a grace for suspension.
    @Test func suspensionAndBlockedQueueWaitsDrawTheirStatus() throws {
        let waits: [(OutgoingQueueState, PendingLook)] = [
            (.waiting, .shown),
            (.parked(.accountRestricted), .notYet),
            (.parked(.accountRestricted), .shown),
            (.behindNotSent, .notYet),
        ]
        let width: CGFloat = 320

        let drawings = try waits.enumerated().map { index, wait in
            let transaction = try TransactionId("paused\(index)")
            var echo = OutgoingEchoItem(transaction: transaction, kind: .message, body: UserText("I can look tomorrow."), phase: .queued, queue: wait.0)
            echo.pendingLook = wait.1
            let row = TimelineItem(id: .item(.outgoing(transaction)), content: .outgoing(echo))
            let height = TimelineRowMetrics.height(of: row, textHeight: 18, textWidth: TimelineRowMetrics.textWidth(inTableOf: width))
            return TimelineRowLines.drawing(for: row, width: width, height: height, context: Self.context(), reveal: .resting)
        }

        let suspended = L10n.timelineWaitingSuspended()
        let blocked = L10n.timelineWaitingBehindNotSent()
        let statuses = drawings.map { drawing in
            let quiet = drawing.lines.filter { $0.style == .secondary && (suspended.contains($0.text) || blocked.contains($0.text)) }
            return quiet.isEmpty ? [] : [quiet.map(\.text).joined(separator: " ")]
        }
        #expect(statuses == [[], [], [suspended], [blocked]])
        #expect(drawings.allSatisfy { $0.failure == nil })
    }

    /// Every wait a send can be in (keys, membership, its own join, the keychain, its thread's root) stays quiet for its
    /// first 2 s, like a send, so the first message of an encrypted room after a key rotation does not flash "Waiting
    /// for encryption keys" before "Delivered"; after 2 s each shows its words.
    @Test func waitsStayQuietForTheirFirstTwoSeconds() throws {
        let waits: [Prerequisite] = try [.keyShares, .encryptionKnown, .completeMembership, .ownJoinObserved, .custodyMirrorWritable, .targetSent(TransactionId("root"))]
        func state(_ wait: Prerequisite, _ look: PendingLook) throws -> SendingState {
            var echo = OutgoingEchoItem(transaction: try TransactionId("w"), kind: .message, body: UserText("Hi"), phase: .waiting(wait), queue: .waiting)
            echo.pendingLook = look
            return SendingState(echo)
        }

        let early = try waits.map { try state($0, .notYet) }
        let late = try waits.map { try state($0, .shown) }

        #expect(early.allSatisfy { $0 == .quiet })
        #expect(late.allSatisfy { if case .status = $0 { true } else { false } })
    }

    /// Of three own messages on their way, the middle one rejected: it grows by the failure line (20 pt), draws the red
    /// glyph centred in the avatar column on the line and "Not delivered" in the text column, while the two still sending
    /// show no line under them, Slack's quiet sending look.
    @Test func failureLineUnderEveryFailedMessage() throws {
        let rows = TranscriptRuns.placed([
            try Self.echo("t1", phase: .sending, at: 0), try Self.echo("t2", phase: .failed(.noAnswer), at: 10), try Self.echo("t3", phase: .sending, at: 20),
        ])
        let heights = rows.map { TimelineRowMetrics.height(of: $0, textHeight: 18, textWidth: 600) }
        let sending = TranscriptRuns.placed([
            try Self.echo("t1", phase: .sending, at: 0), try Self.echo("t2", phase: .sending, at: 10), try Self.echo("t3", phase: .sending, at: 20),
        ])[1]

        let drawings = zip(rows, heights).map { row, height in
            TimelineRowLines.drawing(for: row, width: 900, height: height, context: Self.context(), reveal: .resting)
        }
        let failure = try #require(drawings[1].lines.first { $0.style == .failure })
        let glyph = try #require(drawings[1].marks.first { if case .symbol(.exclamationmarkCircleFill, _, _, _) = $0.shape { true } else { false } })

        #expect(rows.map(\.placement.run) == [.first, .continuation, .continuation])
        #expect(heights[1] == TimelineRowMetrics.height(of: sending, textHeight: 18, textWidth: 600) + 20)
        #expect(heights[2] == TimelineRowMetrics.height(of: sending, textHeight: 18, textWidth: 600))
        #expect(failure.text == "Not delivered")
        #expect(glyph.frame.midX == TimelineRowMetrics.leadingInset + TimelineRowMetrics.avatarSide / 2)
        #expect(abs(glyph.frame.midY - failure.frame.midY) <= 1)
        #expect(!drawings[2].lines.contains { $0.style == .status || $0.style == .failure })
        #expect(!drawings[0].lines.contains { $0.style == .status || $0.style == .failure })
    }

    /// A message the trust policy holds for two people says so in long words; in the thread card's narrow column the
    /// words wrap over the column, every line drawn whole, and Review Devices, the dot and Delete stand on the line below,
    /// Delete ending inside the text column (C-113: the reason is never cut short to keep its actions beside it). In a
    /// wide column the whole sentence shows on one line with its actions beside it.
    @Test func longFailureWordsGiveWayToTheirControls() throws {
        let transaction = try TransactionId("held")
        var held = OutgoingEchoItem(transaction: transaction, kind: .message, body: UserText("Hi"), phase: .blocked(.trustPolicy), queue: .waiting)
        held.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM")
        held.heldBy = [UserText("Ava Chen"), UserText("Ben Ortiz")]
        let row = TimelineItem(id: .item(.outgoing(transaction)), content: .outgoing(held))
        let font = RowLineStyle.failure.font
        func drawn(inTableOf width: CGFloat) throws -> (words: [RowLine], delete: InlineFix, fix: InlineFix, textEnd: CGFloat) {
            let textWidth = TimelineRowMetrics.textWidth(inTableOf: width)
            let height = TimelineRowMetrics.height(of: row, textHeight: 18, textWidth: textWidth)
            let drawing = TimelineRowLines.drawing(for: row, width: width, height: height, context: Self.context(), reveal: .resting)
            let words = drawing.lines.filter { $0.style == .failure }
            let delete = try #require(drawing.failure?.delete)
            let fix = try #require(drawing.failure?.fix)
            return (words, delete, fix, TimelineRowMetrics.textLeading + textWidth)
        }

        let narrow = try drawn(inTableOf: 360)
        let wide = try drawn(inTableOf: 1_100)

        let sentence = wide.words.map(\.text).joined(separator: " ")
        let full = ceil((sentence as NSString).size(withAttributes: [.font: font]).width) + 1
        let cut = narrow.words.filter { $0.frame.width < ceil(($0.text as NSString).size(withAttributes: [.font: font]).width) + 1 }
        #expect(sentence.contains("Ava Chen") && sentence.contains("Ben Ortiz"))
        #expect(narrow.words.count > 1 && narrow.words.map(\.text).joined(separator: " ") == sentence && cut.isEmpty, "\(narrow.words.map(\.text))")
        #expect(narrow.fix.action == .reviewDevices && narrow.fix.frame.minX == TimelineRowMetrics.textLeading)
        #expect(narrow.fix.frame.minY > (narrow.words.last?.frame.midY ?? .infinity))
        #expect(narrow.delete.action == .deleteUnsent && narrow.delete.frame.maxX <= narrow.textEnd)
        #expect(wide.words.count == 1 && wide.words.first?.frame.width == full)
        #expect(wide.fix.frame.minX == (wide.words.first?.frame.maxX ?? 0) + 8 && wide.delete.frame.maxX < wide.textEnd)
    }

    /// A narrow failure keeps its short status and puts its two commands on the available lines below.
    @Test func narrowColumnKeepsTheFailureStatusAndBothCommands() throws {
        let transaction = try TransactionId("held-narrow")
        var held = OutgoingEchoItem(transaction: transaction, kind: .message, body: UserText("Hi"), phase: .blocked(.trustPolicy), queue: .waiting)
        held.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM")
        held.heldBy = [UserText("Ava Chen"), UserText("Ben Ortiz")]
        let row = TimelineItem(id: .item(.outgoing(transaction)), content: .outgoing(held))
        let font = RowLineStyle.failure.font
        func drawn(inTableOf width: CGFloat) throws -> (words: RowLine, controls: FailureControls, textWidth: CGFloat) {
            let textWidth = TimelineRowMetrics.textWidth(inTableOf: width)
            let height = TimelineRowMetrics.height(of: row, textHeight: 18, textWidth: textWidth)
            let drawing = TimelineRowLines.drawing(for: row, width: width, height: height, context: Self.context(), reveal: .resting)
            return (try #require(drawing.lines.first { $0.style == .failure }), try #require(drawing.failure), textWidth)
        }
        let head = ceil(("Not sent" as NSString).size(withAttributes: [.font: font]).width) + 1

        let tight = try drawn(inTableOf: 280)
        let narrowest = try drawn(inTableOf: 150)

        #expect(tight.words.text.hasPrefix("Not sent"))
        #expect(tight.words.frame.width >= min(head, tight.textWidth))
        let fix = try #require(tight.controls.fix)
        let delete = try #require(tight.controls.delete)
        #expect(fix.frame.minY > tight.words.frame.minY && delete.frame.maxX <= TimelineRowMetrics.textLeading + tight.textWidth)
        #expect(narrowest.words.frame.width >= min(head, narrowest.textWidth) && narrowest.words.frame.width > 0)
        let narrowFix = try #require(narrowest.controls.fix)
        let narrowDelete = try #require(narrowest.controls.delete)
        #expect(narrowFix.frame.minY > narrowest.words.frame.minY && narrowDelete.frame.minY > narrowFix.frame.minY)
        #expect(narrowDelete.frame.maxX <= TimelineRowMetrics.textLeading + narrowest.textWidth)
    }

    /// An echo starting a run shows the account's avatar (by its user ID, so the colour does not change when the server
    /// places it), the account's name and the time the timeline first showed it.
    @Test func echoNameRowShowsTheAccountAndItsTime() throws {
        var row = try Self.echo("t1", phase: .sending, at: 0)
        row.placement = RowPlacement(run: .first, ownSender: OwnSender(user: Self.me, label: .named(UserText("Noor Haddad"))))

        let drawing = TimelineRowLines.drawing(for: row, width: 900, height: 80, context: Self.context(), reveal: .resting)

        #expect(drawing.avatar?.user == Self.me.rawValue)
        #expect(drawing.lines.first { $0.style == .sender }?.text == "Noor Haddad")
        #expect(drawing.lines.first { $0.style == .secondary }?.text == "9:00 AM")
    }

    /// A hyphenated title and an inviter's ID remain legible when the room card narrows.
    @Test func anInvitationFitsWrappedNamesAndAnInviterAboveEncryption() throws {
        let name = "weekend-arts-community-projects-and-creators-collective"
        let room = try RoomId("!arts:fabric.test")
        let inviter = InviterName(user: try UserId("@truffle:localhost"), name: UserText("Taylor Winters and team for local projects"))
        var shown = TranscriptIntro(room: room, title: .plain(UserText(name)), direct: false, encryption: .encrypted)
        shown.invitation = inviter
        let item = TimelineItem(id: .invitationStart, content: .boundary(.roomStart))
        let context = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Self.locale, intro: .known(shown))
        let width: CGFloat = 402
        let height = TimelineRowLines.introHeight(
            of: .known(shown), textWidth: TimelineRowMetrics.textWidth(inTableOf: width), locale: Self.locale, today: .unknown)
        let lines = TimelineRowLines.lines(for: item, width: width, height: height, context: context)
        let titles = lines.filter { $0.style == .introTitle }
        let details = lines.filter { $0.style == .notice }
        #expect(titles.count == 2 && titles.map(\.text).joined() == name)
        #expect(details.map(\.text).joined(separator: " ").contains("@truffle:localhost"))
        #expect(lines.allSatisfy { $0.frame.maxY <= height - TimelineRowMetrics.invitationInsets.bottom })
        #expect(zip(lines, lines.dropFirst()).allSatisfy { $0.frame.maxY <= $1.frame.minY })
    }

    /// An invitation's intro (DESIGN 3.15.2, A80) says who invited the account where a joined room's says where it
    /// begins: the 72 pt portrait, the title under it, "Sam Taylor (@sam:example.org) invited you", the encryption line,
    /// and a row height that holds all of it.
    @Test func invitationIntroSaysWhoInvitedTheAccount() throws {
        let room = try RoomId("!invited:fabric.test")
        let sam = try UserId("@sam:example.org")
        let row = TimelineItem(id: .invitationStart, content: .boundary(.roomStart))
        var shown = TranscriptIntro(room: room, title: .plain(UserText("Paper exchange")), direct: false, encryption: .encrypted)
        shown.invitation = InviterName(user: sam, name: UserText("Sam Taylor"))
        let context = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Self.locale, intro: .known(shown))
        let height = TimelineRowLines.introHeight(of: .known(shown), textWidth: 800, locale: Self.locale, today: .unknown)

        let drawing = TimelineRowLines.drawing(for: row, width: 900, height: height, context: context, reveal: .resting)
        let lowest = (drawing.lines.map(\.frame.maxY) + drawing.marks.map(\.frame.maxY)).max() ?? 0

        #expect(drawing.lines.contains { $0.text == InviterText.invitedYou(InviterName(user: sam, name: UserText("Sam Taylor"))) })
        #expect(!drawing.lines.contains { $0.text == L10n.timelineIntroRoom(room: UserText("Paper exchange")) })
        #expect(drawing.lines.contains { $0.text == L10n.timelineIntroEncrypted() })
        #expect(drawing.introAvatar?.frame.width == TimelineRowMetrics.invitationAvatarSide && drawing.introAvatar?.invitation == true)
        #expect(TimelineRowMetrics.invitationAvatarSide == 72)
        #expect(height == lowest + TimelineRowMetrics.invitationInsets.bottom)
    }

    @Test func invitationWithASenderAtTheButtonsKeepsTheRoomAndEncryptionTogether() throws {
        let room = try RoomId("!paper:fabric.test")
        let row = TimelineItem(id: .invitationStart, content: .boundary(.roomStart))
        var shown = TranscriptIntro(room: room, title: .plain(UserText("Paper exchange and print proofs")), direct: false, encryption: .encrypted)
        shown.invitation = InviterName(user: try UserId("@sam:example.org"), name: UserText("Sam Taylor"))
        shown.inviterShownByActions = true
        let context = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Self.locale, intro: .known(shown))
        let width: CGFloat = 380
        let height = TimelineRowLines.introHeight(of: .known(shown), textWidth: TimelineRowMetrics.textWidth(inTableOf: width), locale: Self.locale, today: .unknown)
        let drawing = TimelineRowLines.drawing(for: row, width: width, height: height, context: context, reveal: .resting)
        let avatar = try #require(drawing.introAvatar)
        let words = drawing.lines.map(\.text).joined(separator: " ")
        #expect(words.contains("Paper exchange and print proofs"))
        #expect(words.contains(L10n.timelineIntroEncrypted()))
        #expect(!words.contains("@sam:example.org"))
        #expect(drawing.lines.allSatisfy { $0.frame.maxY <= height && !$0.frame.intersects(avatar.frame) })
    }

    /// Reaction pills that do not fit one line wrap onto the next, as Slack wraps them: in a narrow column twelve
    /// reactions take more than one line, every pill stays inside the column, and the row's height grows by the extra
    /// lines the pills take.
    @Test func reactionsWrapRatherThanDrop() throws {
        let keys = ["👍", "❤️", "🎉", "👀", "😂", "🚀", "✅", "🔥", "💯", "🙏", "👏", "🤔"]
        let reactions = keys.enumerated().map { index, key in ReactionItem(key: key, count: Int64(index + 1), own: .none) }
        let row = try Self.message("$1", from: Self.alice, at: 0, reactions: reactions)
        let narrowText = TimelineRowMetrics.textWidth(inTableOf: 300)

        let wide = TimelineRowMetrics.measure(of: row, textHeight: 18, textWidth: 820)
        let tall = TimelineRowMetrics.measure(of: row, textHeight: 18, textWidth: narrowText)
        let wideReactions = try #require(wide.reactions)
        let tallReactions = try #require(tall.reactions)
        let frames = tallReactions.pills.map(\.frame) + [try #require(tallReactions.addSlot)]

        #expect(Set(frames.map(\.minY)).count > 1)
        #expect(frames.count == keys.count + 1)
        #expect(frames.allSatisfy { $0.maxX <= narrowText })
        #expect(tall.height - wide.height == tallReactions.height - wideReactions.height)
    }

    /// A bounds change cannot wrap the pills until the table installs the matching row measurement.
    @Test func reactionsUseTheCommittedColumnWhileTheRowsBoundsChange() throws {
        let reactions = ["👍", "🎉", "✅", "👀", "🚀"].map { ReactionItem(key: $0, count: 3, own: .none) }
        let item = try Self.message("$1", from: Self.alice, at: 0, reactions: reactions)
        let width: CGFloat = 165
        let measurement = TimelineRowMetrics.measure(of: item, textHeight: 18, textWidth: width)
        let laidOut = try #require(measurement.reactions)
        let handler = SendingRowHandler()
        let row = TimelineRowView()
        row.configure(
            TimelineRowConfiguration(item: item, prepared: nil, textHeight: 18, image: nil, context: Self.context(), handler: handler,
                                     measurement: measurement))

        row.frame = CGRect(x: 0, y: 0, width: 800, height: measurement.height + 30)
        row.layoutSubtreeIfNeeded()
        let frames = row.pills.pills.map(\.frame)

        #expect(laidOut.height > 24)
        #expect(row.pills.frame.minY == TimelineRowMetrics.contentTop(of: item, textWidth: width) + 18 + RowInteractionsLayout.reactionsAbove)
        #expect(row.pills.frame.width == width)
        #expect(row.pills.frame.height == laidOut.height)
        #expect(frames == laidOut.pills.map(\.frame))
    }

    /// An own echo of transaction `id` in `phase`, stamped `seconds` after the fixed instant at 9:00 AM and shown for
    /// more than 2 s, so a pending one shows the pending look.
    static func echo(_ id: String, phase: OutgoingPhase, at seconds: Int64) throws -> TimelineItem {
        let transaction = try TransactionId(id)
        var item = OutgoingEchoItem(transaction: transaction, kind: .message, body: UserText("Hi"), phase: phase, queue: .waiting)
        item.pendingLook = .shown
        item.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000 + seconds * 1_000), time: "9:00 AM")
        return TimelineItem(id: .item(.outgoing(transaction)), content: .outgoing(item))
    }

    /// `text` without the bidirectional isolates the strings put around names and times.
    static func withoutIsolates(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// The fill role of a mark that fills a rectangle.
    static func fill(_ mark: RowMark) -> ColourRole? {
        if case .rounded(_, let fill?, _) = mark.shape { fill } else { nil }
    }

    /// A row context in en_US.
    static func context() -> TimelineRowContext {
        TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: locale)
    }

    /// A text message of `event` from `sender`, `seconds` after a fixed instant, at 9:00 AM, with `reactions`.
    static func message(
        _ event: String, from sender: UserId, at seconds: Int64, mentions: MentionsOfYou = .unmentioned, reactions: [ReactionItem] = []
    ) throws -> TimelineItem {
        let header = EventHeader(
            event: try EventId(event), sender: sender, senderLabel: .named(UserText(sender == me ? "Me" : "Alice")), authorship: sender == me ? .own : .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000 + seconds * 1_000), time: "9:00 AM", edit: .unedited, reactions: reactions, thread: .none,
            authenticity: .notEncrypted)
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "text"), mentions: DocumentMentions(users: [], room: .absent),
            reply: .none, mentionsOfYou: mentions)
        return TimelineItem(id: .item(.event(header.event)), content: .message(item))
    }
}
