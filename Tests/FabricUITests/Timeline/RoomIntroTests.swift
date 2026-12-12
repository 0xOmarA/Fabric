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

/// A room's intro as Slack draws its channel foreword (measured on 2x captures of the reference Slack, 2026-12-05): 88 pt
/// down, the room's hash or padlock and its name in 28 pt Black on a 35 pt line; 8 pt under it who created the room and
/// when, then "This is the very beginning of the # name room." on 26.4 pt lines, the glyph and the name, in Bold, one
/// piece that never breaks; then the encryption line, and the foreword's 25 pt over the day divider.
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
            #expect(people.size == CGSize(width: 180, height: 231))
            #expect(people.maxX + 16 == topic.minX)
        } else if width == 236 {
            #expect(people.height == 44 && people.maxY + 8 == topic.minY)
        }
    }

    /// The table's width.
    static let width: CGFloat = 900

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

    /// A public room's intro: the hash's 22.4 pt of ink in a 28 pt box 20 pt in, centred on the title's line, the name
    /// 2 pt after the box on Slack's baseline; the sentence's words, the hash in its 17.6 pt box 2 pt before the name in
    /// Bold, and "room." after it, all on the first line's baseline 151.5 pt down; the encryption line; and a row that
    /// ends 25 pt under it, on the whole point.
    @Test func aPublicRoomsIntroIsSlacksChannelForeword() throws {
        // Arrange
        let intro = try Self.intro("design-review", access: .open)

        // Act
        let (drawing, height) = Self.drawn(intro)

        // Assert
        let marks = drawing.marks.compactMap { mark in Self.glyph(of: mark).map { (mark.frame, $0) } }
        #expect(marks.count == 2, "\(drawing.marks)")
        let title = try #require(marks.first)
        #expect(title.0 == NSRect(x: 20, y: 91.5, width: 28, height: 28))
        #expect(title.1.glyph == .hash && title.1.colour == .bodyText)
        #expect(abs(SlackGlyph.hash.size(width: title.1.width).width - 22.4) < 0.01)
        let name = try #require(drawing.lines.first { $0.style == .roomIntroTitle })
        #expect(name.text == "design-review" && name.frame.minX == 50 && name.baseline == 116.5)
        let sentence = drawing.lines.filter { [.roomIntroSentence, .roomIntroName].contains($0.style) }
        #expect(sentence.map(\.style) == [.roomIntroSentence, .roomIntroName, .roomIntroSentence], "\(sentence.map(\.text))")
        #expect(sentence.first?.text.hasPrefix("This is the very beginning of the") == true)
        #expect(sentence.last?.text.hasSuffix("room.") == true)
        #expect(sentence.allSatisfy { $0.baseline == 151.5 })
        let inline = try #require(marks.last)
        let bold = sentence[1]
        #expect(bold.text == "design-review")
        #expect(inline.1.glyph == .hash && inline.1.colour == .roomIntroText && inline.0.width == 17.6)
        #expect(abs(inline.0.maxX + 2 - bold.frame.minX) < 0.01 && abs(inline.0.midY - 144.2) < 0.01)
        #expect(drawing.lines.contains { $0.text == L10n.timelineIntroNotEncrypted() })
        #expect(height == 207)
    }

    /// A private room's intro takes the padlock, its title starting 6 pt before the sentence as Slack's does, so the
    /// padlock's ink stands 2 pt before the words under it; the padlock is Slack's 20.2 x 23.5 pt in the title and the
    /// header's at the sentence's size in it.
    @Test func aPrivateRoomsTitleStartsSixPointsBeforeItsSentence() throws {
        // Arrange
        let intro = try Self.intro("design-reference", access: .closed)

        // Act
        let (drawing, _) = Self.drawn(intro)

        // Assert
        let marks = drawing.marks.compactMap { mark in Self.glyph(of: mark).map { (mark.frame, $0) } }
        let title = try #require(marks.first)
        #expect(title.0.minX == 14 && title.1.glyph == .padlock)
        let ink = SlackGlyph.padlock.size(width: title.1.width)
        #expect(abs(ink.width - 20.2) < 0.1 && ink.height == 23.5, "\(ink)")
        #expect(drawing.lines.first { $0.style == .roomIntroTitle }?.frame.minX == 44)
        let inline = try #require(marks.last)
        #expect(inline.1.glyph == .padlock && abs(SlackGlyph.padlock.size(width: inline.1.width).width - 12.7) < 0.05)
    }

    /// In a narrow column the sentence wraps at its spaces and the glyph and the name move to the next line together;
    /// each line takes 26.4 pt more, and the encryption line and the row follow the last.
    @Test func theRoomsGlyphAndNameMoveToTheNextLineTogether() throws {
        // Arrange
        let intro = try Self.intro("quarterly-planning-and-review", access: .open)

        // Act
        let wide = Self.drawn(intro)
        let narrow = Self.drawn(intro, width: 420)

        // Assert
        let bold = try #require(narrow.drawing.lines.first { $0.style == .roomIntroName })
        let first = try #require(narrow.drawing.lines.first { $0.style == .roomIntroSentence })
        #expect(bold.frame.minY > first.frame.minY)
        let inline = try #require(narrow.drawing.marks.last { Self.glyph(of: $0) != nil })
        #expect(abs(inline.frame.maxX + 2 - bold.frame.minX) < 0.01 && inline.frame.minY > bold.frame.minY && inline.frame.maxY < bold.frame.maxY)
        let lines = Set(narrow.drawing.lines.compactMap { [.roomIntroSentence, .roomIntroName].contains($0.style) ? $0.baseline : nil }).count
        #expect(lines >= 2)
        // At this width the title gives back 60 pt of whitespace for wrapping.
        #expect(wide.drawing.lines.first { $0.style == .roomIntroTitle }?.frame.minY == 88)
        #expect(narrow.drawing.lines.first { $0.style == .roomIntroTitle }?.frame.minY == 28)
        #expect(narrow.height == (28 + 35 + 8 + CGFloat(lines) * 26.4 + 6 + 18 + 25).rounded(.up))
    }

    /// A room whose name is also one of the sentence's words ("is" in "This is") is named where the sentence names it,
    /// never inside the word; with its encryption unknown the row has no encryption line and ends 25 pt under the
    /// sentence.
    @Test func aNameThatIsAlsoAWordIsNamedWhereTheSentenceNamesIt() throws {
        // Arrange
        let intro = try Self.intro("is", access: .open, encryption: .unknown)

        // Act
        let (drawing, height) = Self.drawn(intro)

        // Assert
        #expect(drawing.lines.first { $0.style == .roomIntroSentence }?.text.hasPrefix("This is the very beginning of the") == true)
        #expect(drawing.lines.first { $0.style == .roomIntroName }?.text == "is")
        #expect(!drawing.lines.contains { $0.text == L10n.timelineIntroNotEncrypted() || $0.text == L10n.timelineIntroEncrypted() })
        #expect(height == 183)
    }

    /// A room the account created says so first, as Slack's foreword does ("You created this channel yesterday."): the
    /// words run on into the room's sentence after a space, on its line and baseline, and the row keeps its height while
    /// they fit; "today" on the day itself, the day written out before it, and with its year in another year.
    @Test func aRoomYouCreatedSaysSoBeforeWhereItBegins() throws {
        // Arrange
        let days = [Self.today, try DayStamp(year: 2026, month: 12, day: 4), try DayStamp(year: 2026, month: 11, day: 17), try DayStamp(year: 2025, month: 12, day: 4)]
        var intro = try Self.intro("design-review", access: .open)

        // Act
        let drawn = try days.map { day in
            intro.creation = try Self.creation(on: day, own: true)
            return Self.drawn(intro, today: .known(Self.today), width: 1400)
        }

        // Assert
        let openings = drawn.map { $0.drawing.lines.first { $0.style == .roomIntroSentence }.map { SideListsTests.withoutIsolation($0.text) } }
        #expect(
            openings == [
                "You created this room today. This is the very beginning of the", "You created this room yesterday. This is the very beginning of the",
                "You created this room on November 17th. This is the very beginning of the",
                "You created this room on December 4th, 2025. This is the very beginning of the",
            ])
        for (drawing, height) in drawn {
            let sentence = drawing.lines.filter { [.roomIntroSentence, .roomIntroName].contains($0.style) }
            #expect(sentence.allSatisfy { $0.baseline == 151.5 } && sentence.first?.frame.minX == 20, "\(sentence.map(\.text))")
            #expect(height == 207)
        }
    }

    /// A room someone else created names them first as Slack's member mention ("@Sam Taylor created this room
    /// yesterday."): the name in the link colour at the sentence's size on the mention pill, 2 pt of fill either side and
    /// the font's ascender to its descender, the words after it on the same baseline; their user ID while they have no
    /// name. A long sentence in a narrow column wraps, and the row grows a line.
    @Test func aRoomSomeoneElseCreatedNamesThemAsAMention() throws {
        // Arrange
        var intro = try Self.intro("design-review", access: .open)
        intro.creation = try Self.creation(on: try DayStamp(year: 2026, month: 12, day: 4))
        var unnamed = intro
        unnamed.creation = try Self.creation(on: try DayStamp(year: 2026, month: 12, day: 4), named: false)
        let plain = try Self.intro("design-review", access: .open)

        // Act
        let (drawing, height) = Self.drawn(intro, today: .known(Self.today), width: 1400)
        let anonymous = Self.drawn(unnamed, today: .known(Self.today), width: 1400).drawing
        let narrow = Self.drawn(intro, today: .known(Self.today), width: 700)
        let narrowPlain = Self.drawn(plain, today: .known(Self.today), width: 700)

        // Assert
        let mention = try #require(drawing.lines.first { $0.style == .roomIntroMention })
        #expect(mention.text == "@Sam Taylor" && mention.frame.minX == 20 && mention.baseline == 151.5)
        let pill = try #require(drawing.marks.first { $0.shape == .rounded(radius: 3, fill: .mentionOtherFill, edge: nil) })
        let font = RowLineStyle.roomIntroMention.font
        #expect(font == RowLineStyle.roomIntroSentence.font && RowLineStyle.roomIntroMention.color == RowLineStyle.mention.color)
        #expect(pill.frame.minX == mention.frame.minX - 2 && abs(pill.frame.maxX - (mention.frame.maxX + 1)) < 0.01, "\(pill.frame) \(mention.frame)")
        #expect(abs(pill.frame.minY - (151.5 - font.ascender)) < 0.01 && abs(pill.frame.maxY - (151.5 - font.descender)) < 0.01)
        let words = try #require(drawing.lines.first { $0.style == .roomIntroSentence })
        #expect(words.text == "created this room yesterday. This is the very beginning of the" && words.baseline == 151.5)
        #expect(words.frame.minX > mention.frame.maxX)
        #expect(height == 207)
        #expect(anonymous.lines.first { $0.style == .roomIntroMention }?.text == "@sam:fabric.test")
        #expect(narrowPlain.height == 207 && narrow.height == (206.4 + 26.4).rounded(.up), "\(narrow.height) \(narrowPlain.height)")
    }
}
