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

    /// A run's rows measure as Slack's (`messages/012`, `013`): the first puts the 36 pt avatar 20 pt from the leading
    /// edge and 8 pt from the row's top, the name at the 64 pt text column with its baseline 20.8 pt down (the 22 pt name
    /// row 4 pt down) and the time 6 pt after the name on the same baseline; a one-line first row is 52 pt and a one-line
    /// continuation 30 pt. A continuation has no avatar and no name, and shows its short time ("4:43") in the gutter,
    /// right-aligned to the avatar column's trailing edge on its text's baseline, only when revealed. The text column
    /// runs to 20 pt before the trailing edge, with no measure of its own.
    @Test func messageRowMetricsMatchSpec() throws {
        // Arrange
        let rows = TranscriptRuns.placed([try Self.message("$1", from: Self.alice, at: 0), try Self.message("$2", from: Self.alice, at: 30)])
        let context = Self.context()
        let first = TimelineRowMetrics.height(of: rows[0], textHeight: 22, textWidth: 600)
        let continuation = TimelineRowMetrics.height(of: rows[1], textHeight: 22, textWidth: 600)

        // Act
        let head = TimelineRowLines.drawing(for: rows[0], width: 900, height: first, context: context, reveal: .resting)
        let resting = TimelineRowLines.drawing(for: rows[1], width: 900, height: continuation, context: context, reveal: .resting)
        let revealed = TimelineRowLines.drawing(for: rows[1], width: 900, height: continuation, context: context, reveal: .revealed)

        // Assert
        #expect(first == 52)
        #expect(continuation == 30)
        #expect(head.avatar?.frame == NSRect(x: 20, y: 8, width: 36, height: 36))
        let name = try #require(head.lines.first { $0.style == .sender })
        let time = try #require(head.lines.first { $0.style == .secondary })
        #expect(name.text == "Alice" && name.frame.minX == 64)
        #expect(abs(name.frame.minY + RowLineStyle.sender.font.ascender - 20.8) < 0.2)
        #expect(time.text == "9:00 AM" && time.frame.minX == name.frame.maxX + 6)
        #expect(abs((time.frame.minY + RowLineStyle.secondary.font.ascender) - (name.frame.minY + RowLineStyle.sender.font.ascender)) < 0.01)
        #expect(resting.avatar == nil && resting.lines.isEmpty)
        let gutter = try #require(revealed.lines.first)
        #expect(gutter.style == .gutterTime && gutter.frame.maxX == 56 && gutter.alignment == .trailing)
        #expect(Self.withoutIsolates(gutter.text).wholeMatch(of: /\d{1,2}:\d{2}/) != nil, "the gutter time \(gutter.text) has no day period")
        #expect(abs(gutter.frame.minY + RowLineStyle.gutterTime.font.ascender - (4 + 16.8)) < 0.2)
        #expect(TimelineRowMetrics.textWidth(inTableOf: 2000) == 1916)
        #expect(TimelineRowMetrics.textWidth(inTableOf: 600) == CGFloat(516))
    }

    /// The live row uses the selected sender and timestamp sizes and reserves room for both in a narrow column.
    @Test func largeTranscriptHeadersKeepTheirSharedBaselineAndReserveTimeWidth() throws {
        // Arrange
        let item = try Self.message("$large-header", from: Self.alice, at: 0)
        let scale = TranscriptScale.size30
        let width: CGFloat = 344
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: width)
        let handler = SendingRowHandler()
        let row = TimelineRowView()

        // Act
        let measurement = TimelineRowMetrics.measure(of: item, textHeight: 44, textWidth: textWidth, scale: scale)
        row.configure(
            TimelineRowConfiguration(
                item: item, prepared: nil, textHeight: 44, image: nil, context: Self.context(), handler: handler,
                previewScale: scale, columnWidth: textWidth, measurement: measurement))
        row.frame = CGRect(x: 0, y: 0, width: width, height: measurement.height)
        row.layoutSubtreeIfNeeded()

        // Assert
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

    /// A message that mentions the account's user takes no row tint, as Slack lets the yellow pill carry the mention on a
    /// plain row (`messages/023`, `024`): a highlighted message with a pill of the user, or with `@room`, draws neither a
    /// tint nor the badge; a highlighted message that shows no such pill (`m.mentions` only) draws the highlight badge, "@"
    /// on the yellow pill fill 6 pt after the time and before the shield, and starts a run; a pill without the highlight
    /// and the account's own messages draw nothing. The open thread root alone keeps its yellow tint.
    @Test func mentionsOfYouTakeNoTintAndTheBadgeOnlyWithoutAPill() throws {
        // Arrange
        let pill = try Self.message("$1", from: Self.alice, at: 0, mentions: MentionsOfYou(pills: .naming(Self.me), highlight: .highlighted))
        let room = try Self.message("$2", from: Self.alice, at: 0, mentions: MentionsOfYou(pills: .none, highlight: .highlighted, roomPill: .present))
        let pillOnly = try Self.message("$3", from: Self.alice, at: 0, mentions: MentionsOfYou(pills: .naming(Self.me), highlight: .notHighlighted))
        let own = try Self.message("$4", from: Self.me, at: 0, mentions: MentionsOfYou(pills: .none, highlight: .highlighted))
        let bare = try Self.message("$5", from: Self.alice, at: 0, mentions: MentionsOfYou(pills: .none, highlight: .highlighted))
        let earlier = try Self.message("$6", from: Self.alice, at: -30)

        // Act
        let drawings = [pill, room, pillOnly, own, bare].map { row in
            TimelineRowLines.drawing(for: row, width: 900, height: 60, context: Self.context(), reveal: .resting)
        }
        let root = TimelineRowLines.drawing(for: pill, width: 900, height: 60, context: Self.context(), reveal: .resting, thread: .openBeside)
        let runs = TranscriptRuns.placed([earlier, bare]).map(\.placement.run)

        // Assert
        #expect(drawings[0...3].allSatisfy { $0.marks.compactMap(Self.fill).isEmpty })
        #expect(drawings[0...3].allSatisfy { !$0.lines.contains { $0.style == .highlightBadge } })
        let badge = try #require(drawings[4].lines.first { $0.style == .highlightBadge })
        let time = try #require(drawings[4].lines.first { $0.style == .secondary })
        let fill = try #require(drawings[4].marks.first { Self.fill($0) == .mentionSelfFill })
        #expect(badge.text == "@")
        #expect(abs(fill.frame.minX - (time.frame.minX + (time.text as NSString).size(withAttributes: [.font: time.style.font]).width + 6)) < 1)
        #expect(fill.frame.minX < badge.frame.minX && fill.frame.maxX > badge.frame.maxX - 1)
        #expect(drawings[4].marks.compactMap(Self.fill) == [.mentionSelfFill])
        #expect(root.marks.compactMap(Self.fill) == [.threadRootTint])
        #expect(runs == [.first, .first])
    }

    /// The day divider says "Today" and "Yesterday" from the current day, the weekday, month and day within its year,
    /// and the month, day and year before it, the day an ordinal as Slack writes it; without a known day it keeps the
    /// full date.
    @Test func dayDividersFollowTheRules() throws {
        // Arrange
        let today = TranscriptToday.known(try DayStamp(year: 2026, month: 10, day: 28))
        let days = [(2026, 10, 28), (2026, 10, 27), (2026, 10, 26), (2025, 10, 26), (2026, 1, 1)]

        // Act
        let labels = try days.map { year, month, day in
            DayDividerLabel.text(of: DaySeparatorItem(day: try DayStamp(year: year, month: month, day: day), text: "full"), today: today, locale: Self.locale)
        }
        let unknown = DayDividerLabel.text(
            of: DaySeparatorItem(day: try DayStamp(year: 2026, month: 10, day: 28), text: "Wednesday, October 28, 2026"), today: .unknown, locale: Self.locale)
        let newYear = DayDividerLabel.text(
            of: DaySeparatorItem(day: try DayStamp(year: 2025, month: 12, day: 31), text: "full"), today: .known(try DayStamp(year: 2026, month: 1, day: 1)),
            locale: Self.locale)

        // Assert
        #expect(labels == ["Today", "Yesterday", "Monday, October 26th", "October 26th, 2025", "Thursday, January 1st"])
        #expect(unknown == "Wednesday, October 28, 2026")
        #expect(newYear == "Yesterday")
    }

    /// On a Mac whose calendar is Persian or Buddhist, the formatter stamps each day in that calendar's time zone and
    /// the divider names it in that calendar: the real month, day, weekday and year, "Yesterday" for the day before,
    /// and the year only when the day lies in an earlier year of the user's calendar. Today is November 8, 2026 (Aban 17,
    /// 1405; or January 5, 2026, Dey 15, 1404), and the days are November 7 and 6, March 1, 2026 and December 20, 2025.
    @Test func dayDividersNameDaysInTheUsersCalendar() throws {
        // Arrange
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

        // Act
        let persian = try labels(.persian, "en_US@calendar=persian", now: 1_794_139_200_000, of: instants)
        let persianNewYear = try labels(.persian, "en_US@calendar=persian", now: 1_767_614_400_000, of: [1_766_232_000_000])
        let buddhist = try labels(.buddhist, "en_US@calendar=buddhist", now: 1_794_139_200_000, of: instants)

        // Assert
        #expect(persian == ["Yesterday", "Friday, Aban 15", "Esfand 10, 1404 AP", "Azar 29, 1404 AP"])
        #expect(persianNewYear == ["Saturday, Azar 29"])
        #expect(buddhist == ["Yesterday", "Friday, November 6", "Sunday, March 1", "December 20, 2568 BE"])
    }

    /// A sent or read message shows nothing under it, as in Slack (owner 2026-11-08): the account's newest placed message
    /// draws only its name row and is as tall as the same message from Alice; a message its server accepted that is not
    /// placed yet, and one still sending after its first 2 s, draw only their name row too and are no taller.
    @Test func sentAndReadMessagesShowNothingUnderThem() throws {
        // Arrange
        let mine = TranscriptRuns.placed([try Self.message("$0", from: Self.alice, at: -10), try Self.message("$1", from: Self.me, at: 0)])[1]
        let theirs = try Self.message("$2", from: Self.alice, at: 0)
        let accepted = try Self.echo("sent", phase: .sent(try EventId("$sent")), at: 0)
        let sending = try Self.echo("sending", phase: .sending, at: 0)
        let rows = [mine, theirs, accepted, sending]

        // Act
        let heights = rows.map { TimelineRowMetrics.height(of: $0, textHeight: 22, textWidth: 600) }
        let words = zip(rows, heights).map { row, height in
            TimelineRowLines.drawing(for: row, width: 900, height: height, context: Self.context(), reveal: .resting).lines.map(\.style)
        }

        // Assert
        #expect(heights == [52, 52, 52, 52])
        #expect(words.allSatisfy { $0 == [.sender, .secondary] }, "\(words)")
    }

    /// The typing line names one or two people typing, says "Several people are typing…" for three or more, and hides
    /// while nobody types.
    @Test func typingBubbleAppearsWhenAnotherUserTypes() throws {
        // Arrange
        let line = TypingLineView(frame: NSRect(x: 0, y: 0, width: 300, height: 18))
        let members = try ["Ben Ortiz", "Ava Chen", "Maya Lindqvist"].enumerated().map { index, name in
            TypingMember(user: try UserId("@t\(index):fabric.test"), name: .named(UserText(name)))
        }

        // Act
        let shown = (0...3).map { count -> (String?, Bool) in
            line.show(Array(members.prefix(count)))
            return (line.text.map(Self.withoutIsolates), line.isHidden)
        }

        // Assert
        #expect(shown.map(\.0) == [nil, "Ben Ortiz is typing…", "Ben Ortiz and Ava Chen are typing…", "Several people are typing…"])
        #expect(shown.map(\.1) == [true, false, false, false])
    }

    /// Each sending state of DESIGN 3.12.2 reads its words from the phase and the queue, as the row's label and the
    /// message's delivery row say them: a send says nothing for its first 2 s and "Sending…" after them, waits grey, a
    /// send parked while the account is suspended "Waiting · Account suspended" and never red, an upload "Sending…", and
    /// every blocked or failed phase red with its reason; a trust-policy block names the people it waits for, one or two
    /// by name and three or more by count.
    @Test func sendingStatesFollowTheTable() throws {
        // Arrange
        let people = ["Ava Chen", "Ben Ortiz", "Chloé Moreau"].map(UserText.init)
        let cases: [(OutgoingPhase, OutgoingQueueState, [UserText])] = [
            (.sending, .running, []),
            (.queued, .waiting, []),
            (.waiting(.keyShares), .waiting, []),
            (.sending, .parked(.accountRestricted), []),
            (.uploading(done: 40, total: 100), .running, []),
            (.sent(try EventId("$sent")), .finished, []),
            (.blocked(.trustPolicy), .parked(.blockedByPolicy), []),
            (.blocked(.trustPolicy), .parked(.blockedByPolicy), Array(people.prefix(1))),
            (.blocked(.trustPolicy), .parked(.blockedByPolicy), Array(people.prefix(2))),
            (.blocked(.trustPolicy), .parked(.blockedByPolicy), people),
            (.blocked(.fileTooLarge(limit: 100)), .failed(.gaveUp), []),
            (.failed(.noAnswer), .failed(.gaveUp), []),
            (.failed(.notJoined), .failed(.gaveUp), []),
            (.failed(.encryptionUnsupported(algorithm: "m.megolm.v2")), .failed(.gaveUp), []),
        ]

        // Act
        let shown = try cases.enumerated().map { index, entry -> String in
            var echo = OutgoingEchoItem(transaction: try TransactionId("s\(index)"), kind: .message, body: UserText("Hi"), phase: entry.0, queue: entry.1)
            echo.heldBy = entry.2
            echo.pendingLook = index == 0 ? .notYet : .shown
            switch SendingState(echo) {
            case .quiet: return "quiet"
            case .status(let words): return "status " + Self.withoutIsolates(words)
            case .failure(let words): return "failure " + Self.withoutIsolates(words)
            case .notice(let title, _): return "notice " + Self.withoutIsolates(title)
            }
        }

        // Assert
        #expect(
            shown == [
                "quiet", "status Sending…", "status Waiting for encryption keys", "status Waiting · Account suspended", "status Sending…", "status Delivered",
                "failure Not sent", "failure Not sent · Ava Chen's identity changed", "failure Not sent · Ava Chen and Ben Ortiz changed identity",
                "failure Not sent · 3 people changed identity", "failure Not sent · Too large", "failure Not delivered",
                "failure Not sent · You left this conversation", "failure Not sent · Encryption not supported",
            ])
    }

    /// Only actionable waits draw a muted status, with a grace for suspension.
    @Test func suspensionAndBlockedQueueWaitsDrawTheirStatus() throws {
        // Arrange
        let waits: [(OutgoingQueueState, PendingLook)] = [
            (.waiting, .shown),
            (.parked(.accountRestricted), .notYet),
            (.parked(.accountRestricted), .shown),
            (.behindNotSent, .notYet),
        ]
        let width: CGFloat = 320

        // Act
        let drawings = try waits.enumerated().map { index, wait in
            let transaction = try TransactionId("paused\(index)")
            var echo = OutgoingEchoItem(transaction: transaction, kind: .message, body: UserText("I can look tomorrow."), phase: .queued, queue: wait.0)
            echo.pendingLook = wait.1
            let row = TimelineItem(id: .item(.outgoing(transaction)), content: .outgoing(echo))
            let height = TimelineRowMetrics.height(of: row, textHeight: 18, textWidth: TimelineRowMetrics.textWidth(inTableOf: width))
            return TimelineRowLines.drawing(for: row, width: width, height: height, context: Self.context(), reveal: .resting)
        }

        // Assert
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
        // Arrange
        let waits: [Prerequisite] = try [.keyShares, .encryptionKnown, .completeMembership, .ownJoinObserved, .custodyMirrorWritable, .targetSent(TransactionId("root"))]
        func state(_ wait: Prerequisite, _ look: PendingLook) throws -> SendingState {
            var echo = OutgoingEchoItem(transaction: try TransactionId("w"), kind: .message, body: UserText("Hi"), phase: .waiting(wait), queue: .waiting)
            echo.pendingLook = look
            return SendingState(echo)
        }

        // Act
        let early = try waits.map { try state($0, .notYet) }
        let late = try waits.map { try state($0, .shown) }

        // Assert
        #expect(early.allSatisfy { $0 == .quiet })
        #expect(late.allSatisfy { if case .status = $0 { true } else { false } })
    }

    /// Of three own messages on their way, the middle one rejected: it grows by the failure line (20 pt), draws the red
    /// glyph centred in the avatar column on the line and "Not delivered" in the text column, while the two still sending
    /// show no line under them, Slack's quiet sending look.
    @Test func failureLineUnderEveryFailedMessage() throws {
        // Arrange
        let rows = TranscriptRuns.placed([
            try Self.echo("t1", phase: .sending, at: 0), try Self.echo("t2", phase: .failed(.noAnswer), at: 10), try Self.echo("t3", phase: .sending, at: 20),
        ])
        let heights = rows.map { TimelineRowMetrics.height(of: $0, textHeight: 18, textWidth: 600) }
        let sending = TranscriptRuns.placed([
            try Self.echo("t1", phase: .sending, at: 0), try Self.echo("t2", phase: .sending, at: 10), try Self.echo("t3", phase: .sending, at: 20),
        ])[1]

        // Act
        let drawings = zip(rows, heights).map { row, height in
            TimelineRowLines.drawing(for: row, width: 900, height: height, context: Self.context(), reveal: .resting)
        }
        let failure = try #require(drawings[1].lines.first { $0.style == .failure })
        let glyph = try #require(drawings[1].marks.first { if case .symbol(.exclamationmarkCircleFill, _, _, _) = $0.shape { true } else { false } })

        // Assert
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
        // Arrange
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

        // Act
        let narrow = try drawn(inTableOf: 360)
        let wide = try drawn(inTableOf: 1_100)

        // Assert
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
        // Arrange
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

        // Act
        let tight = try drawn(inTableOf: 280)
        let narrowest = try drawn(inTableOf: 150)

        // Assert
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
        // Arrange
        var row = try Self.echo("t1", phase: .sending, at: 0)
        row.placement = RowPlacement(run: .first, ownSender: OwnSender(user: Self.me, label: .named(UserText("Noor Haddad"))))

        // Act
        let drawing = TimelineRowLines.drawing(for: row, width: 900, height: 80, context: Self.context(), reveal: .resting)

        // Assert
        #expect(drawing.avatar?.user == Self.me.rawValue)
        #expect(drawing.lines.first { $0.style == .sender }?.text == "Noor Haddad")
        #expect(drawing.lines.first { $0.style == .secondary }?.text == "9:00 AM")
    }

    /// The intro states the conversation's encryption once: the encrypted line with its shield, the not-encrypted
    /// line with the slashed shield, or no line while it is unknown; a one-to-one conversation's sentence names the
    /// person as Slack's mention pill names them (`owner/02`: "@The colleague" in link blue on the blue pill fill, the
    /// words around it in the body's colour), a room's names the room.
    @Test func introStatesEncryptionOnce() throws {
        // Arrange
        let room = try RoomId("!intro:fabric.test")
        let intro = TimelineItem(id: .readMarker, content: .boundary(.roomStart))
        let statements = [L10n.timelineIntroEncrypted(), L10n.timelineIntroNotEncrypted()]
        func drawing(_ encryption: IntroEncryption, direct: Bool) -> RowDrawing {
            let shown = TranscriptIntro(room: room, title: .plain(UserText("Design Review")), direct: direct, encryption: encryption)
            let context = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Self.locale, intro: .known(shown))
            return TimelineRowLines.drawing(for: intro, width: 900, height: TimelineRowMetrics.introHeight, context: context, reveal: .resting)
        }

        // Act
        let encrypted = drawing(.encrypted, direct: false)
        let plain = drawing(.notEncrypted, direct: true)
        let unknown = drawing(.unknown, direct: false)
        let symbols = [encrypted, plain, unknown].map { $0.marks.compactMap { mark -> SymbolName? in if case .symbol(let name, _, _, _) = mark.shape { name } else { nil } } }

        // Assert
        #expect(encrypted.lines.filter { statements.contains($0.text) }.map(\.text) == [L10n.timelineIntroEncrypted()])
        #expect(plain.lines.filter { statements.contains($0.text) }.map(\.text) == [L10n.timelineIntroNotEncrypted()])
        #expect(!unknown.lines.contains { statements.contains($0.text) })
        #expect(symbols == [[.checkmarkShield], [.shieldSlash], []])
        #expect(encrypted.lines.contains { $0.text == L10n.timelineIntroRoom(room: UserText("Design Review")) })
        let sentence = plain.lines.filter { $0.style == .introSentence || $0.style == .mention }
        let name = try #require(sentence.first { $0.style == .mention })
        let pill = try #require(plain.marks.first { if case .rounded(_, .mentionOtherFill?, _) = $0.shape { true } else { false } })
        #expect(sentence.map(\.text).joined() == L10n.timelineIntroDirect(person: UserText("@Design Review")))
        #expect(name.text == "@Design Review")
        #expect(pill.frame.minX < name.frame.minX && pill.frame.maxX > name.frame.minX + (name.text as NSString).size(withAttributes: [.font: name.style.font]).width)
        #expect(sentence.map(\.frame.minX) == sentence.map(\.frame.minX).sorted())
        #expect(encrypted.introAvatar != nil)
    }

    /// An invitation's intro (DESIGN 3.15.2, A80) says who invited the account where a joined room's says where it
    /// begins: the 72 pt portrait, the title under it, "Sam Taylor (@sam:example.org) invited you", the encryption line,
    /// and a row height that holds all of it.
    @Test func invitationIntroSaysWhoInvitedTheAccount() throws {
        // Arrange
        let room = try RoomId("!invited:fabric.test")
        let sam = try UserId("@sam:example.org")
        let row = TimelineItem(id: .invitationStart, content: .boundary(.roomStart))
        var shown = TranscriptIntro(room: room, title: .plain(UserText("Paper exchange")), direct: false, encryption: .encrypted)
        shown.invitation = InviterName(user: sam, name: UserText("Sam Taylor"))
        let context = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Self.locale, intro: .known(shown))
        let height = TimelineRowLines.introHeight(of: .known(shown), textWidth: 800, locale: Self.locale)

        // Act
        let drawing = TimelineRowLines.drawing(for: row, width: 900, height: height, context: context, reveal: .resting)
        let lowest = (drawing.lines.map(\.frame.maxY) + drawing.marks.map(\.frame.maxY)).max() ?? 0

        // Assert
        #expect(drawing.lines.contains { $0.text == InviterText.invitedYou(InviterName(user: sam, name: UserText("Sam Taylor"))) })
        #expect(!drawing.lines.contains { $0.text == L10n.timelineIntroRoom(room: UserText("Paper exchange")) })
        #expect(drawing.lines.contains { $0.text == L10n.timelineIntroEncrypted() })
        #expect(drawing.introAvatar?.frame.width == TimelineRowMetrics.invitationAvatarSide && drawing.introAvatar?.invitation == true)
        #expect(TimelineRowMetrics.invitationAvatarSide == 72)
        #expect(height == lowest + TimelineRowMetrics.invitationInsets.bottom)
    }

    /// Reaction pills that do not fit one line wrap onto the next, as Slack wraps them: in a narrow column twelve
    /// reactions take more than one line, every pill stays inside the column, and the row's height grows by the extra
    /// lines the pills take.
    @Test func reactionsWrapRatherThanDrop() throws {
        // Arrange
        let keys = ["👍", "❤️", "🎉", "👀", "😂", "🚀", "✅", "🔥", "💯", "🙏", "👏", "🤔"]
        let reactions = keys.enumerated().map { index, key in ReactionItem(key: key, count: Int64(index + 1), own: .none) }
        let row = try Self.message("$1", from: Self.alice, at: 0, reactions: reactions)
        let narrowText = TimelineRowMetrics.textWidth(inTableOf: 300)

        // Act
        let wide = TimelineRowMetrics.measure(of: row, textHeight: 18, textWidth: 820)
        let tall = TimelineRowMetrics.measure(of: row, textHeight: 18, textWidth: narrowText)
        let wideReactions = try #require(wide.reactions)
        let tallReactions = try #require(tall.reactions)
        let frames = tallReactions.pills.map(\.frame) + [try #require(tallReactions.addSlot)]

        // Assert
        #expect(Set(frames.map(\.minY)).count > 1)
        #expect(frames.count == keys.count + 1)
        #expect(frames.allSatisfy { $0.maxX <= narrowText })
        #expect(tall.height - wide.height == tallReactions.height - wideReactions.height)
    }

    /// A bounds change cannot wrap the pills until the table installs the matching row measurement.
    @Test func reactionsUseTheCommittedColumnWhileTheRowsBoundsChange() throws {
        // Arrange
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

        // Act
        row.frame = CGRect(x: 0, y: 0, width: 800, height: measurement.height + 30)
        row.layoutSubtreeIfNeeded()
        let frames = row.pills.pills.map(\.frame)

        // Assert
        #expect(laidOut.height > 24)
        #expect(row.pills.frame.minY == TimelineRowMetrics.contentTop(of: item) + 18 + RowInteractionsLayout.reactionsAbove)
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
