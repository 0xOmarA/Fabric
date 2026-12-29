import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricStrings
import FabricSync
import Foundation
import Testing

@testable import FabricUI

/// The room introduction lays out the name, creator, security information and available actions together.
@MainActor
struct RoomIntroTests {
    @Test func firstStepsRespectAccountAndRoomPermissions() throws {
        let admin = try WhoReactedTests.capabilities(levels: #"{"users":{"@me:example.org":100}}"#)
        let member = try WhoReactedTests.capabilities(levels: #"{"invite":0,"state_default":50}"#)
        let gated = try WhoReactedTests.capabilities(levels: #"{"invite":50,"events":{"m.room.topic":0}}"#)
        let guest = AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded))
        for step in [IntroSetup.invite, .topic] {
            #expect(step.isOffered(to: .member, in: admin))
            #expect(!step.isOffered(to: guest, in: admin))
            #expect(step.isOffered(to: .member, in: member) == (step == .invite))
            #expect(step.isOffered(to: .member, in: gated) == (step == .topic))
        }
    }

    @Test(arguments: [CGFloat(236), 332, 390, 520, 1010])
    func setupControlsFitAfterTheLastLineAndBeforeTheDayDivider(width: CGFloat) throws {
        var intro = try Self.intro("design-reference", access: .closed)
        intro.creation = try Self.creation(on: Self.today, own: true)
        intro.setup = [.invite, .topic]
        let (drawing, height) = Self.drawn(intro, today: .known(Self.today), width: width)
        #expect(drawing.setupCards.map(\.step) == [.invite, .topic])
        let people = try #require(drawing.setupCards.first?.frame)
        let topic = try #require(drawing.setupCards.last?.frame)
        #expect(!people.intersects(topic))
        #expect(people.minY >= (drawing.lines.map { $0.frame.maxY }.max() ?? 0) + 12)
        #expect(people.minX >= 0 && topic.maxX <= width)
        #expect(height == topic.maxY + RoomIntroTokens.bottom)
        if width == 1010 {
            #expect(people.width > people.height && people.size == topic.size)
            #expect(people.maxX + 16 == topic.minX)
        } else if width == 236 {
            #expect(people.height == 44 && people.maxY + 8 == topic.minY)
        }
    }

    static let width: CGFloat = 900

    @Test func theFirstPostGivesTheConversationSpaceWithoutTakingAwayItsActions() throws {
        var intro = try Self.intro("Van and keys", access: .closed)
        intro.creation = try Self.creation(on: Self.today, own: true)
        intro.setup = [.invite, .topic]
        let welcome = Self.drawn(intro, today: .known(Self.today))
        intro.hasMessages = true
        let underway = Self.drawn(intro, today: .known(Self.today))
        #expect(underway.height < welcome.height)
        #expect(underway.drawing.setupCards.map(\.step) == [.invite, .topic])
        #expect(underway.drawing.lines.contains { $0.text == L10n.timelineIntroNotEncrypted() })
        #expect(underway.drawing.setupCards.allSatisfy { $0.frame.maxY <= underway.height })
    }

    @Test(arguments: [CGFloat(238), 375, 380, 392, 421, 525])
    func firstDayActionsFitBelowAMultilineTitle(viewport: CGFloat) throws {
        var intro = try Self.intro("Opening week · gallery and print schedule · Saturday morning workshops", access: .closed)
        intro.creation = try Self.creation(on: Self.today, own: true)
        intro.setup = [.invite, .topic]
        intro.setupViewportHeight = viewport
        let (drawing, height) = Self.drawn(intro, today: .known(Self.today), width: 464)
        let first = try #require(drawing.lines.first { $0.style == .roomIntroTitle })
        let notice = try #require(drawing.lines.first { $0.text == L10n.timelineIntroNotEncrypted() })
        let card = try #require(drawing.setupCards.first?.frame)
        #expect(card.minY > notice.frame.maxY)
        #expect(card.height >= 44 && card.height <= 84)
        #expect(card.maxY - first.frame.minY + 12 <= viewport)
        #expect(drawing.setupCards.last?.frame.maxY == height - RoomIntroTokens.bottom)
    }

    @Test(arguments: [CGFloat(400), 460, 620, 990])
    func longTitleRemainsLegibleAboveTheCreatorAndEncryptionNotice(width: CGFloat) throws {
        let name = "Autumn collection · Manama · printed programme"
        var intro = try Self.intro(name, access: .closed)
        intro.creation = try Self.creation(on: Self.today, own: true)
        let (drawing, height) = Self.drawn(intro, today: .known(Self.today), width: width)
        let title = drawing.lines.filter { $0.style == .roomIntroTitle }
        let caption = drawing.lines.filter { $0.style == .roomIntroSentence }
        #expect(title.map(\.text).joined(separator: " ") == name)
        for line in title {
            let length = (line.text as NSString).size(withAttributes: [.font: line.font]).width
            #expect(length <= line.frame.width + 0.5)
        }
        #expect(caption.map(\.text).joined(separator: " ") == "You created this room today.")
        let notice = try #require(drawing.lines.first { $0.text == L10n.timelineIntroNotEncrypted() })
        let heading = try #require(title.last)
        let creator = try #require(caption.first)
        #expect(heading.frame.maxY <= creator.frame.minY && creator.frame.maxY <= notice.frame.minY)
        #expect(notice.frame.maxY + 8 <= height)
        if width == 400 { #expect(title.count == 2) }
    }

    /// A room's intro titled `name`, with `access` and `encryption`.
    static func intro(_ name: String, access: RoomAccessGlyph, encryption: IntroEncryption = .notEncrypted) throws -> TranscriptIntro {
        var intro = TranscriptIntro(room: try RoomId("!room:fabric.test"), title: .plain(UserText(name)), direct: false, encryption: encryption)
        intro.access = access
        return intro
    }

    /// The intro row of `intro` in a table `width` wide on the day `today`, and its height.
    static func drawn(_ intro: TranscriptIntro, today: TranscriptToday = .unknown, width: CGFloat = width) -> (drawing: RowDrawing, height: CGFloat) {
        let item = TimelineItem(id: .readMarker, content: .boundary(.roomStart))
        let locale = TranscriptRowTests.locale
        let context = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: locale, today: today, intro: .known(intro))
        let height = TimelineRowLines.introHeight(
            of: .known(intro), textWidth: TimelineRowMetrics.textWidth(inTableOf: width), locale: locale, today: today)
        return (TimelineRowLines.drawing(for: item, width: width, height: height, context: context, reveal: .resting), height)
    }

    /// The day the creation tests take as today.
    static let today = try! DayStamp(year: 2026, month: 12, day: 5)

    /// A creation by Sam Taylor, or by the account, on `day`.
    static func creation(on day: DayStamp, own: Bool = false, named: Bool = true) throws -> IntroCreation {
        IntroCreation(creator: try UserId("@sam:fabric.test"), isOwn: own, name: named ? UserText("Sam Taylor") : nil, day: day)
    }

    /// The glyph and its width that `mark` draws, when it draws one of Slack's glyphs.
    static func glyph(of mark: RowMark) -> (glyph: SlackGlyph, width: CGFloat, colour: ColourRole)? {
        guard case .slackGlyph(let glyph, let width, let colour) = mark.shape else {
            return nil
        }
        return (glyph, width, colour)
    }

    @Test func aPublicRoomNamesItselfOnceAtTheStartOfItsHistory() throws {
        let intro = try Self.intro("design-review", access: .open)

        let (drawing, height) = Self.drawn(intro)

        let marks = drawing.marks.compactMap { mark in Self.glyph(of: mark).map { (mark.frame, $0) } }
        #expect(marks.count == 1, "\(drawing.marks)")
        let title = try #require(marks.first)
        #expect(title.0 == NSRect(x: 20, y: 91.5, width: 28, height: 28))
        #expect(title.1.glyph == .hash && title.1.colour == .bodyText)
        #expect(abs(SlackGlyph.hash.size(width: title.1.width).width - 22.4) < 0.01)
        let name = try #require(drawing.lines.first { $0.style == .roomIntroTitle })
        #expect(name.text == "design-review" && name.frame.minX == 50 && name.baseline == 116.5)
        let sentence = try #require(drawing.lines.first { $0.style == .roomIntroSentence })
        #expect(sentence.text == L10n.timelineIntroRoom() && sentence.baseline == 151.5)
        #expect(drawing.lines.contains { $0.text == L10n.timelineIntroNotEncrypted() })
        #expect(height == 207)
    }

    /// The padlock's ink is aligned with the words below the title.
    @Test func aPrivateRoomsTitleStartsSixPointsBeforeItsSentence() throws {
        let intro = try Self.intro("design-reference", access: .closed)

        let (drawing, _) = Self.drawn(intro)

        let marks = drawing.marks.compactMap { mark in Self.glyph(of: mark).map { (mark.frame, $0) } }
        let title = try #require(marks.first)
        #expect(title.0.minX == 14 && title.1.glyph == .padlock)
        let ink = SlackGlyph.padlock.size(width: title.1.width)
        #expect(abs(ink.width - 20.2) < 0.1 && ink.height == 23.5, "\(ink)")
        #expect(drawing.lines.first { $0.style == .roomIntroTitle }?.frame.minX == 44)
        #expect(marks.count == 1)
    }

    @Test func anUnknownEncryptionStateMakesNoClaimInTheIntroduction() throws {
        let intro = try Self.intro("Paper exchange", access: .open, encryption: .unknown)
        let (drawing, height) = Self.drawn(intro)
        #expect(!drawing.lines.contains { $0.text == L10n.timelineIntroNotEncrypted() || $0.text == L10n.timelineIntroEncrypted() })
        #expect(height == 183)
    }

    @Test func aRoomYouCreatedShowsItsCreationDateOnce() throws {
        let days = [Self.today, try DayStamp(year: 2026, month: 12, day: 4), try DayStamp(year: 2026, month: 11, day: 17), try DayStamp(year: 2025, month: 12, day: 4)]
        var intro = try Self.intro("design-review", access: .open)

        let drawn = try days.map { day in
            intro.creation = try Self.creation(on: day, own: true)
            return Self.drawn(intro, today: .known(Self.today), width: 1400)
        }

        let openings = drawn.map { $0.drawing.lines.first { $0.style == .roomIntroSentence }.map { SideListsTests.withoutIsolation($0.text) } }
        #expect(
            openings == [
                "You created this room today.", "You created this room yesterday.",
                "You created this room on November 17th.",
                "You created this room on December 4th, 2025.",
            ])
        for (drawing, height) in drawn {
            let sentence = drawing.lines.filter { $0.style == .roomIntroSentence }
            #expect(sentence.allSatisfy { $0.baseline == 151.5 } && sentence.first?.frame.minX == 20, "\(sentence.map(\.text))")
            #expect(height == 207)
        }
    }

    /// A room someone else created names them first as Slack's member mention ("@Sam Taylor created this room
    /// yesterday."): the name in the link colour at the sentence's size on the mention pill, 2 pt of fill either side and
    /// the font's ascender to its descender, the words after it on the same baseline; their user ID while they have no
    /// name. A long sentence in a narrow column wraps, and the row grows a line.
    @Test func aRoomSomeoneElseCreatedNamesThemAsAMention() throws {
        var intro = try Self.intro("design-review", access: .open)
        intro.creation = try Self.creation(on: try DayStamp(year: 2026, month: 12, day: 4))
        var unnamed = intro
        unnamed.creation = try Self.creation(on: try DayStamp(year: 2026, month: 12, day: 4), named: false)

        let (drawing, height) = Self.drawn(intro, today: .known(Self.today), width: 1400)
        let anonymous = Self.drawn(unnamed, today: .known(Self.today), width: 1400).drawing
        let narrow = Self.drawn(intro, today: .known(Self.today), width: 270)

        let mention = try #require(drawing.lines.first { $0.style == .roomIntroMention })
        #expect(mention.text == "@Sam Taylor" && mention.frame.minX == 20 && mention.baseline == 151.5)
        let pill = try #require(drawing.marks.first { $0.shape == .rounded(radius: 3, fill: .mentionOtherFill, edge: nil) })
        let font = RowLineStyle.roomIntroMention.font
        #expect(font == RowLineStyle.roomIntroSentence.font && RowLineStyle.roomIntroMention.color == RowLineStyle.mention.color)
        #expect(pill.frame.minX == mention.frame.minX - 2 && abs(pill.frame.maxX - (mention.frame.maxX + 1)) < 0.01, "\(pill.frame) \(mention.frame)")
        #expect(abs(pill.frame.minY - (151.5 - font.ascender)) < 0.01 && abs(pill.frame.maxY - (151.5 - font.descender)) < 0.01)
        let words = try #require(drawing.lines.first { $0.style == .roomIntroSentence })
        #expect(words.text == "created this room yesterday." && words.baseline == 151.5)
        #expect(words.frame.minX > mention.frame.maxX)
        #expect(height == 207)
        #expect(anonymous.lines.first { $0.style == .roomIntroMention }?.text == "@sam:fabric.test")
        let first = try #require(narrow.drawing.lines.first { $0.style == .roomIntroMention })
        #expect(narrow.drawing.lines.contains { $0.style == .roomIntroSentence && $0.frame.minY >= first.frame.maxY })
    }
}
