import AppKit
import FabricComponents
import FabricCore
import FabricE2EE
import FabricRichText
import FabricStore
import FabricStrings
import FabricSync
import FabricTextLayout
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// How the transcript shows people (DESIGN C28, C29, C39, C40, C46, C53): their photos on run avatars, replies bars, the
/// DM intro and the Seen by list; the DM intro's presence mark, its View Profile button's states, its sentence in a
/// narrow column and a group's intro; a rich reply's badge slot; and quiet rows that wrap rather than cut off.
@MainActor
struct TranscriptPeopleTests {
    /// The table's width.
    static let width: CGFloat = 900
    /// Alice.
    static let alice = try! UserId("@alice:fabric.test")
    /// Alice's picture.
    static let picture = try! MxcUri("mxc://fabric.test/alice")
    /// A decoded picture: a 1 × 1 PNG.
    static let image: CGImage = try! RoomListAvatarTests.image()

    /// A run's first row whose sender has a picture shows it once decoded, in place of the default avatar; the replies
    /// bar shows each replier's picture the same way; without the decoded picture both keep the default avatar.
    @Test func runAvatarAndRepliersShowPeoplesPhotos() throws {
        // Arrange
        var header = try Self.header("$photo", from: Self.alice, avatar: Self.picture)
        header = Self.rooting(header, repliers: [ThreadReplier(user: Self.alice, name: UserText("Alice"), avatar: Self.picture)])
        let item = Self.message(header)
        let handler = QuietHandler()
        let photos = [PersonPhoto(uri: Self.picture, pixels: TimelinePeoplePhotos.rowPixels): Self.image]

        // Act
        let shown = Self.row(item, photos: photos, handler: handler)
        let waiting = Self.row(item, photos: [:], handler: handler)

        // Assert
        #expect(shown.avatarContent == .photo(Self.image))
        #expect(shown.repliesBar.replierFaces == [.photo(Self.image)])
        #expect(waiting.avatarContent == .defaultAvatar(userID: Self.alice))
        #expect(TimelinePeoplePhotos.wanted(by: [item], intro: .unknown) == [PersonPhoto(uri: Self.picture, pixels: TimelinePeoplePhotos.rowPixels)])
    }

    /// The direct intro shows the person's picture at the intro's size once decoded; the Seen by list's people show
    /// theirs, and take one that arrives while the menu is open.
    @Test func introAndSeenByShowPeoplesPhotos() throws {
        // Arrange
        let room = try RoomId("!dm:fabric.test")
        let intro = TranscriptIntro(room: room, title: .plain(UserText("Alice")), direct: true, encryption: .encrypted, person: Self.alice, personAvatar: Self.picture)
        let item = TimelineItem(id: .readMarker, content: .boundary(.roomStart))
        let context = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"), intro: .known(intro))
        let handler = QuietHandler()
        let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 300))
        let reader = NamedReader(reader: MessageReader(user: Self.alice, readAt: nil), name: .named(UserText("Alice")), avatar: Self.picture)
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: nil, keyEquivalent: "")
        let mine = try Self.message(Self.header("$mine", from: try UserId("@me:fabric.test"), avatar: nil))

        // Act
        row.configure(
            TimelineRowConfiguration(
                item: item, prepared: nil, textHeight: 0, image: nil, context: context, handler: handler,
                photos: [PersonPhoto(uri: Self.picture, pixels: TimelinePeoplePhotos.introPixels): Self.image]))
        row.layoutSubtreeIfNeeded()
        let section = try #require(MessageMenuReceipts.append(to: menu, item: mine, times: .current, today: .unknown))
        section.fill(.readers([reader]), times: .current, today: .unknown, target: handler, selector: #selector(QuietHandler.chosen(_:)))
        let before = section.listedFaces[Self.alice]
        section.showPhotos([PersonPhoto(uri: Self.picture, pixels: TimelinePeoplePhotos.rowPixels): Self.image])

        // Assert
        #expect(row.introAvatarContent == .photo(Self.image))
        #expect(TimelinePeoplePhotos.wanted(by: [], intro: .known(intro)) == [PersonPhoto(uri: Self.picture, pixels: TimelinePeoplePhotos.introPixels)])
        #expect(before == .defaultAvatar(userID: Self.alice))
        #expect(section.listedFaces[Self.alice] == .photo(Self.image))
    }

    /// The direct intro marks the person's presence right after their name, as Slack's does (`owner/02`'s "The
    /// colleague ○"): away rings, online fills, 10 pt, 9 pt after the name, centred on its capitals; offline or unknown
    /// draws nothing.
    @Test func directIntroMarksPresenceAfterTheName() throws {
        // Arrange
        let room = try RoomId("!dm:fabric.test")
        let intro = TranscriptIntro(room: room, title: .plain(UserText("The colleague")), direct: true, encryption: .encrypted, person: Self.alice)
        let item = TimelineItem(id: .readMarker, content: .boundary(.roomStart))
        func drawing(_ presence: PresenceMark?) -> RowDrawing {
            let context = TimelineRowContext(
                backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"), intro: .known(intro), introPresence: presence)
            return TimelineRowLines.drawing(for: item, width: Self.width, height: 300, context: context, reveal: .resting)
        }

        // Act
        let away = drawing(.away)
        let online = drawing(.online)
        let unknown = drawing(nil)

        // Assert
        let title = try #require(away.lines.first { $0.style == .introPersonTitle })
        let font = RowLineStyle.introPersonTitle.font
        let nameEnd = title.frame.minX + ceil(("The colleague" as NSString).size(withAttributes: [.font: font]).width)
        let ring = try #require(away.marks.first { if case .ring = $0.shape { true } else { false } })
        #expect(ring.shape == .ring(width: 1.5, colour: .presenceAway) && ring.frame.width == 10 && ring.frame.height == 10)
        #expect(abs(ring.frame.minX - (nameEnd + 9)) <= 1)
        #expect(abs(ring.frame.midY - (title.frame.minY + font.ascender - font.capHeight / 2)) < 0.01)
        #expect(online.marks.contains { $0.frame == ring.frame && $0.shape == .rounded(radius: 5, fill: .presenceOnline, edge: nil) })
        #expect(!unknown.marks.contains { $0.frame == ring.frame })
    }

    /// The View Profile button has Slack's states: at rest it draws nothing over the row's outline; hovered it fills; held
    /// down it darkens; it draws its focus ring in the outline's shape, and loses its hover when the row is reused.
    @Test func viewProfileButtonHoversAndPresses() throws {
        // Arrange
        let room = try RoomId("!dm:fabric.test")
        let intro = TranscriptIntro(room: room, title: .plain(UserText("Alice")), direct: true, encryption: .encrypted, person: Self.alice)
        let item = TimelineItem(id: .readMarker, content: .boundary(.roomStart))
        let context = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"), intro: .known(intro))
        let handler = QuietHandler()
        let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 300))
        row.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 0, image: nil, context: context, handler: handler))
        row.layoutSubtreeIfNeeded()
        let button = try #require(row.viewProfileButton)

        // Act
        let resting = button.look
        button.setHovering(true)
        let hovered = button.look
        button.isHighlighted = true
        let pressed = button.look
        button.isHighlighted = false
        row.prepareForReuse()
        let reused = button.look
        let departed = row.viewProfileButton == nil && row.introAvatarContent == nil
        row.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 0, image: nil, context: context, handler: handler))
        row.layoutSubtreeIfNeeded()

        // Assert
        #expect(departed && row.viewProfileButton === button)
        #expect(resting == .resting && hovered == .hovered && pressed == .pressed && reused == .resting)
        #expect(button.focusRingType == .exterior && button.focusRingMaskBounds == button.bounds)
    }

    /// In a narrow column the intro sentence wraps its words before the name too, and the name's pill moves to a line of
    /// its own whole rather than being squeezed: its width is the name's.
    @Test func narrowIntroSentenceKeepsTheNamePillWhole() throws {
        // Arrange
        let room = try RoomId("!dm:fabric.test")
        let name = "Bartholomew Featherstonehaugh"
        let intro = TranscriptIntro(room: room, title: .plain(UserText(name)), direct: true, encryption: .encrypted, person: Self.alice)
        let item = TimelineItem(id: .readMarker, content: .boundary(.roomStart))
        let context = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"), intro: .known(intro))

        // Act
        let drawing = TimelineRowLines.drawing(for: item, width: 330, height: 400, context: context, reveal: .resting)

        // Assert
        let font = RowLineStyle.mention.font
        let pill = try #require(drawing.lines.first { $0.style == .mention })
        let nameWidth = ceil(("@" + name as NSString).size(withAttributes: [.font: font]).width)
        #expect(pill.frame.width >= nameWidth)
        let sentence = drawing.lines.filter { $0.style == .introSentence }
        let column = TimelineRowMetrics.textWidth(inTableOf: 330) + TimelineRowMetrics.textLeading - TimelineRowMetrics.leadingInset
        #expect(sentence.allSatisfy { $0.frame.maxX <= TimelineRowMetrics.leadingInset + column + 1 })
        #expect(Set(sentence.map(\.frame.minY)).count >= 3)
        #expect(sentence.first?.text.hasPrefix("This") == true && sentence.first.map { $0.frame.minY < pill.frame.minY } == true)
    }

    /// A direct conversation with two other members draws a room's intro, the same lines at the same height, never the
    /// one-to-one intro naming everyone in one pill: no View Profile, no mention pill.
    @Test func groupDirectConversationDrawsARoomsIntro() throws {
        // Arrange
        let room = try RoomId("!group:fabric.test")
        let locale = Locale(identifier: "en_US")
        var intro = TranscriptIntro(room: room, title: .plain(UserText("Alice and Bob")), direct: true, encryption: .encrypted)
        intro.group = true
        let roomIntro = TranscriptIntro(room: room, title: .plain(UserText("Alice and Bob")), direct: false, encryption: .encrypted)
        let item = TimelineItem(id: .readMarker, content: .boundary(.roomStart))
        func context(_ intro: TranscriptIntro) -> TimelineRowContext {
            TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: locale, intro: .known(intro))
        }
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: Self.width)

        // Act
        let drawing = TimelineRowLines.drawing(for: item, width: Self.width, height: 300, context: context(intro), reveal: .resting)
        let roomDrawing = TimelineRowLines.drawing(for: item, width: Self.width, height: 300, context: context(roomIntro), reveal: .resting)
        let height = TimelineRowLines.introHeight(of: .known(intro), textWidth: textWidth, locale: locale, today: .unknown)
        let roomHeight = TimelineRowLines.introHeight(of: .known(roomIntro), textWidth: textWidth, locale: locale, today: .unknown)

        // Assert
        #expect(drawing.profileButton == nil)
        #expect(!drawing.lines.contains { $0.style == .mention || $0.style == .introPersonTitle })
        #expect(!drawing.lines.isEmpty && drawing.lines.map(\.text) == roomDrawing.lines.map(\.text))
        #expect(height == roomHeight)
    }

    /// A rich reply that also draws an authenticity shield places the shield after the "replied to" context, 6 pt on, never
    /// under it.
    @Test func badgeSlotFollowsARichReplysContext() throws {
        // Arrange
        let original = Self.message(try Self.header("$original", from: Self.alice, avatar: nil))
        guard case .item(.event(let originalEvent)) = original.id else {
            return
        }
        let header = try Self.header("$reply", from: Self.alice, avatar: nil, authenticity: .decrypted(.notCrossSigned))
        let reply = TimelineItem(
            id: .item(.event(header.event)),
            content: .message(
                MessageItem(
                    header: header, style: .text, document: RichContent.document(plainBody: "agreed"), mentions: DocumentMentions(users: [], room: .absent),
                    reply: .to(ReplyQuote(event: originalEvent, target: .shown(original.content))),
                    mentionsOfYou: MentionsOfYou(pills: .none, highlight: .highlighted))))
        let handler = QuietHandler()

        // Act
        let row = Self.row(reply, photos: [:], handler: handler)

        // Assert
        #expect(!row.drawnMarks.contains { $0.shape == .rounded(radius: 3, fill: .mentionSelfFill, edge: nil) })
        let badge = try #require(row.drawnMarks.first { $0.shape == .symbol(.exclamationmarkShield, size: 11, weight: .regular, colour: .metaText) })
        #expect(!row.replyContext.isHidden)
        #expect(badge.frame.minX >= row.replyContext.frame.maxX + FabricMetric[.contextToBadge] - 0.01)
        #expect(!badge.frame.intersects(row.replyContext.frame))
    }

    /// A folded run's sentence longer than a narrow column wraps onto further 20 pt lines with the time after its last
    /// word, and the row grows by those lines, as Slack's quiet rows wrap; in a wide column it keeps its one line.
    @Test func longSystemRowWrapsInANarrowColumn() throws {
        // Arrange
        let changes = try (0..<3).map { index in
            MembershipChange(subject: try UserId("@person\(index):fabric.test"), subjectName: UserText("Person Number \(index)"), kind: .joined, reason: nil)
        } + [MembershipChange(subject: try UserId("@leaver:fabric.test"), subjectName: UserText("Somebody Leaving"), kind: .left, reason: nil)]
        let run = CollapsedRun(changes: changes, hiddenEvents: 0, time: "9:03 AM")
        let item = TimelineItem(id: .readMarker, content: .collapsedRun(run))
        let narrowWidth: CGFloat = 300
        let narrowText = TimelineRowMetrics.textWidth(inTableOf: narrowWidth)

        // Act
        let narrowHeight = TimelineRowMetrics.height(of: item, textHeight: 0, textWidth: narrowText)
        let narrow = TimelineRowLines.drawing(for: item, width: narrowWidth, height: narrowHeight, context: Self.context, reveal: .resting)
        let wideHeight = TimelineRowMetrics.height(of: item, textHeight: 0, textWidth: TimelineRowMetrics.textWidth(inTableOf: 1400))

        // Assert
        let summary = narrow.lines.filter { $0.style == .summary }
        let time = try #require(narrow.lines.first { $0.style == .secondary })
        let count = TimelineRowLines.systemLineCount(of: item, textWidth: narrowText)
        #expect(summary.count >= 2 && time.text == "9:03 AM")
        #expect(narrow.lines.allSatisfy { $0.frame.maxX <= TimelineRowMetrics.textLeading + narrowText + 0.5 })
        #expect(summary.map(\.text).joined(separator: " ").filter { $0 != "\u{2068}" && $0 != "\u{2069}" } == RunSentence.text(of: run).filter { $0 != "\u{2068}" && $0 != "\u{2069}" })
        #expect(time.frame.minY >= (summary.map(\.frame.minY).max() ?? 0) - 3)
        #expect(count >= 2 && narrowHeight == TimelineRowMetrics.compactHeight + CGFloat(count - 1) * 20)
        #expect(wideHeight == TimelineRowMetrics.compactHeight)
    }

    // MARK: Fixtures

    /// A live English context.
    static let context = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"))

    /// The header of `event` from `sender`, with their picture `avatar`.
    static func header(_ event: String, from sender: UserId, avatar: MxcUri?, authenticity: AuthenticityMark = .notEncrypted) throws -> EventHeader {
        var header = EventHeader(
            event: try EventId(event), sender: sender, senderLabel: .named(UserText("Alice")), authorship: sender == alice ? .others : .own,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM", edit: .unedited, reactions: [], thread: .none,
            authenticity: authenticity)
        header.senderAvatar = avatar
        return header
    }

    /// `header` rooting a thread of one reply by `repliers`.
    static func rooting(_ header: EventHeader, repliers: [ThreadReplier]) -> EventHeader {
        var rooted = EventHeader(
            event: header.event, sender: header.sender, senderLabel: header.senderLabel, authorship: header.authorship, timestamp: header.timestamp,
            time: header.time, edit: header.edit, reactions: header.reactions, thread: .root(replies: .exact(1), participation: .no),
            authenticity: header.authenticity)
        rooted.senderAvatar = header.senderAvatar
        rooted.replies = RepliesSummary(repliers: repliers, day: "Nov 14", time: "9:00 AM", stamp: nil)
        return rooted
    }

    /// A text message of `header`.
    static func message(_ header: EventHeader) -> TimelineItem {
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "text"), mentions: DocumentMentions(users: [], room: .absent), reply: .none,
            mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(header.event)), content: .message(item))
    }

    /// A row view showing `item` at its height, with `photos` decoded, laid out.
    static func row(_ item: TimelineItem, photos: [PersonPhoto: CGImage], handler: any TimelineRowHandling) -> TimelineRowView {
        let height = TimelineRowMetrics.height(of: item, textHeight: 22, textWidth: TimelineRowMetrics.textWidth(inTableOf: width))
        let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        row.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 22, image: nil, context: context, handler: handler, photos: photos))
        row.layoutSubtreeIfNeeded()
        return row
    }
}

/// A row handler that does nothing, held by the test so the row's weak reference stays alive.
@MainActor
private final class QuietHandler: NSObject, TimelineRowHandling {
    /// Does nothing.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {}

    /// Opens nothing.
    func open(_ target: RegionTarget) {}

    /// Ignores focus.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}

    /// A Seen by person was chosen.
    @objc func chosen(_ sender: NSMenuItem) {}
}
