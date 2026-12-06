import FabricCore
import FabricRichText
import Testing

@testable import FabricTextLayout

/// Regions, hit-testing, selection and copying: what the timeline's text view asks of a prepared text
/// (ES 1.7.4, 1.8.5).
struct InteractionTests {
    /// The typical message yields a pill region named from the member store and a link region whose target is the
    /// link's URL, in document order, each covering exactly its visible text.
    @Test func linksAndPillsBecomeRegionsWithTheirTargets() throws {
        // Arrange
        let names = TableMentionNames(users: ["@alice:example.org": "Alice Liddell"])
        let request = try LayoutFixtures.request(html: LayoutFixtures.typicalMessage, names: names)

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        let regions = prepared.interactiveRegions
        #expect(regions.count == 2)
        guard case .mention(.user(let user), nil) = regions.first?.target, case .link(let link) = regions.last?.target else {
            Issue.record("unexpected targets \(regions.map(\.target))")
            return
        }
        #expect(user.rawValue == "@alice:example.org")
        #expect(link.url.rawValue == "https://ci.example.org/runs/1234")
        #expect(regions.map { prepared.text(in: $0.range) } == ["@Alice Liddell", "run 1234"])
        #expect(regions.allSatisfy { !$0.rects.isEmpty && $0.rects.allSatisfy { $0.width > 0 } })
    }

    /// A `matrix:` URI pill keeps the action it asks for where it applies, so activating it carries the intent (spec
    /// appendices, "Matrix URI scheme"), and drops one that does not apply; a matrix.to pill asks for nothing.
    @Test func matrixURIPillRegionsCarryTheirAction() throws {
        // Arrange
        let html = Self.actionPills

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        #expect(
            prepared.interactiveRegions.map(\.target) == [
                .mention(.user(try UserId("@alice:x.org")), action: .chat), .mention(.room(.alias(try RoomAlias("#plans:x.org")), via: []), action: .join),
                .mention(.user(try UserId("@bob:x.org")), action: nil), .mention(.user(try UserId("@carol:x.org")), action: nil),
            ])
    }

    /// Pills of `matrix:` URIs with an applicable action, an action that does not apply, and a matrix.to pill.
    private static let actionPills = #"<a href="matrix:u/alice:x.org?action=chat">chat</a> <a href="matrix:r/plans:x.org?action=join">join</a> "#
        + #"<a href="matrix:u/bob:x.org?action=join">Bob</a> <a href="https://matrix.to/#/@carol:x.org">Carol</a>"#

    /// A pill whose member is unknown shows the user ID, whatever its link text says (the hostile-input audit's A7), and
    /// so does one with no text; a person's pill reads "@" before the name, once.
    @Test func unknownPillShowsTheIdentifier() throws {
        // Arrange
        let html = "<a href=\"https://matrix.to/#/@bob:x.org\">Bobby</a> <a href=\"https://matrix.to/#/@carol:x.org\"></a>"

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        #expect(prepared.interactiveRegions.map { prepared.text(in: $0.range) } == ["@bob:x.org", "@carol:x.org"])
    }

    /// The point at the middle of a region's rectangle finds that region; a point in plain text finds none.
    @Test func pointInsideALinkFindsItsRegion() throws {
        // Arrange
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: LayoutFixtures.typicalMessage))
        let link = try #require(prepared.interactiveRegions.last)
        let rect = try #require(link.rects.first)

        // Act
        let hit = prepared.region(at: LayoutPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2))
        let miss = prepared.region(at: LayoutPoint(x: 1, y: rect.y + rect.height / 2))

        // Assert
        #expect(hit == link)
        #expect(miss == nil)
    }

    /// Hit-testing maps the left of the first line to the start, a point far right of the last line to the end of
    /// the text, and a point in the middle of a word to a boundary inside that word.
    @Test func characterIndexFollowsThePointer() throws {
        // Arrange
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(plain: "hello world"))
        let world = try #require(prepared.selectionRects(for: prepared.snapped(6..<11)).first)

        // Act
        let start = prepared.characterIndex(at: LayoutPoint(x: -20, y: 2))
        let end = prepared.characterIndex(at: LayoutPoint(x: 5_000, y: 2))
        let inside = prepared.characterIndex(at: LayoutPoint(x: world.x + world.width / 2, y: world.y + 2))

        // Assert
        #expect(start.utf16Offset == 0)
        #expect(end.utf16Offset == 11)
        #expect((7...10).contains(inside.utf16Offset))
    }

    /// A selection across a wrapped line has one rectangle per line, and copying it gives the selected text with
    /// an inline image replaced by its alt text.
    @Test func selectionSpansLinesAndCopiesAltText() throws {
        // Arrange
        let html = "start <img src=\"mxc://x.org/e\" alt=\":party:\"> " + String(repeating: "filler words ", count: 20) + "end"
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html, width: 200))

        // Act
        let rects = prepared.selectionRects(for: prepared.fullRange)
        let copied = prepared.text(in: prepared.fullRange)

        // Assert
        #expect(prepared.lines.count > 1)
        #expect(rects.count == prepared.lines.count)
        #expect(copied.hasPrefix("start :party: filler words"))
        #expect(copied.hasSuffix("end"))
        #expect(!copied.contains("\u{FFFC}"))
    }

    /// A spoiler is a region and a cover decoration over the same text, so revealing it changes no geometry.
    @Test func spoilerIsARegionWithACoverOverTheSameText() throws {
        // Arrange
        let html = "plot: <span data-mx-spoiler=\"ending\">the butler did it</span>"

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let region = try #require(prepared.interactiveRegions.first)
        let cover = try #require(prepared.decorations.first { $0.kind == .spoiler(SpoilerID(ordinal: 0)) })
        #expect(region.target == .spoiler(SpoilerID(ordinal: 0)))
        #expect(prepared.text(in: region.range) == "the butler did it")
        #expect(cover.rects == region.rects)
    }

    /// A mention gets a pill decoration over exactly its region and a link gets none (`mentions.md`: mentions look
    /// different from other links): no decoration of any kind lies over the link "run 1234".
    @Test func mentionGetsAPillDecorationOverItsTextAndALinkGetsNone() throws {
        // Arrange
        let names = TableMentionNames(users: ["@alice:example.org": "Alice Liddell"])
        let request = try LayoutFixtures.request(html: LayoutFixtures.typicalMessage, names: names)
        let alice = try UserId("@alice:example.org")

        // Act
        let prepared = TextLayoutEngine.preparedText(for: request)

        // Assert
        let pills = prepared.decorations.filter { if case .pill = $0.kind { true } else { false } }
        let mention = try #require(prepared.interactiveRegions.first { $0.target == .mention(.user(alice)) })
        let link = try #require(prepared.interactiveRegions.first { if case .link = $0.target { true } else { false } })
        let overLink = prepared.decorations.filter { decoration in
            decoration.rects.contains { rect in link.rects.contains { Self.overlap(rect, $0) } }
        }
        #expect(pills.map(\.kind) == [.pill(.user(alice))])
        #expect(pills.first?.rects == mention.rects)
        #expect(prepared.text(in: mention.range) == "@Alice Liddell")
        #expect(prepared.text(in: link.range) == "run 1234")
        #expect(overLink.isEmpty, "\(overLink.map(\.kind))")
    }

    /// A room alias link and `@room` are pills too, each with its own target; `@room` names no place, so only the room
    /// pill is an interactive region (DESIGN C41).
    @Test func roomAndAtRoomMentionsAlsoGetPills() throws {
        // Arrange
        let html = "join <a href=\"https://matrix.to/#/%23lobby:example.org\">the lobby</a>, @room"

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let targets = prepared.decorations.compactMap { decoration -> MentionTarget? in
            guard case .pill(let target) = decoration.kind else {
                return nil
            }
            return target
        }
        guard targets.count == 2, case .room(let room, _) = targets.first else {
            Issue.record("unexpected pills \(targets)")
            return
        }
        #expect(room.rawValue == "#lobby:example.org")
        #expect(targets.last == .roomNotification)
        #expect(prepared.decorations.filter { if case .pill = $0.kind { true } else { false } }.map(\.rects).first == prepared.interactiveRegions.map(\.rects).first)
        #expect(prepared.interactiveRegions.count == 1)
    }

    /// The pill of a member whose name becomes known covers the longer name: its rectangles are the mention region's,
    /// over the name when it is known and over the user ID when it is not.
    @Test func pillRectsFollowARemeasuredName() throws {
        // Arrange
        let known = try LayoutFixtures.request(html: LayoutFixtures.typicalMessage, names: TableMentionNames(users: ["@alice:example.org": "Alice Pleasance Liddell"]))
        let unknown = try LayoutFixtures.request(html: LayoutFixtures.typicalMessage)

        // Act
        let named = TextLayoutEngine.preparedText(for: known)
        let unnamed = TextLayoutEngine.preparedText(for: unknown)

        // Assert
        let namedPill = try #require(named.decorations.first { if case .pill = $0.kind { true } else { false } })
        let unnamedPill = try #require(unnamed.decorations.first { if case .pill = $0.kind { true } else { false } })
        let namedRegion = try #require(named.interactiveRegions.first)
        let unnamedRegion = try #require(unnamed.interactiveRegions.first)
        #expect(named.text(in: namedRegion.range) == "@Alice Pleasance Liddell")
        #expect(unnamed.text(in: unnamedRegion.range) == "@alice:example.org")
        #expect(namedPill.rects == namedRegion.rects)
        #expect(unnamedPill.rects == unnamedRegion.rects)
        #expect(namedPill.rects.map(\.width).reduce(0, +) != unnamedPill.rects.map(\.width).reduce(0, +))
    }

    /// A pill shows the name this Mac knows for its person, else the identifier, never the sender's link text (the
    /// hostile-input audit's A7): a person pill reading "@Alice (IT)" shows its user ID; a room not known yet is never
    /// its ID, but the link's words as plain link text with no pill; `@room` is drawn but is no interactive region
    /// (DESIGN C41).
    @Test func aPillShowsTheKnownNameOrTheIdentifierNeverTheLinkText() throws {
        // Arrange
        let html = "<a href='https://matrix.to/#/!x:evil.org'>#announcements</a> <a href='https://matrix.to/#/@mallory:evil.org'>@Alice (IT)</a>"
            + " <a href='https://matrix.to/#/@alice:example.org'>someone else</a> @room"
        let names = TableMentionNames(users: ["@alice:example.org": "Alice Liddell"])

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html, names: names))
        let pills = prepared.interactiveRegions.map { prepared.text(in: $0.range) }
        let text = prepared.text(in: prepared.fullRange)
        let drawnPills = prepared.decorations.filter { if case .pill = $0.kind { true } else { false } }

        // Assert
        #expect(pills == ["#announcements", "@mallory:evil.org", "@Alice Liddell"])
        #expect(drawnPills.count == 3, "the two person pills and @room; the unknown room draws none")
        #expect(!text.contains("!x:evil.org") && !text.contains("(IT)") && !text.contains("someone else"), "\(text)")
        #expect(text.hasSuffix("@room"), "\(text)")
    }

    /// A link to a message with the sender's words over it (the real-window check I2, 2026-11-18): the words stay as
    /// link text with no pill behind them, and the message's pill follows, named by the window's names; both open the
    /// message. The same link whose text is its bare address is the pill alone.
    @Test func aMessageLinkKeepsTheSendersWordsWithItsPillAfterThemAndABareOneIsThePill() throws {
        // Arrange
        let html = "see <a href='https://matrix.to/#/!big:example.org/$first:example.org'>the first message of the big room</a>"
            + " or <a href='https://matrix.to/#/!big:example.org/$first:example.org'>https://matrix.to/#/!big:example.org/$first:example.org</a>"
        let message = MentionTarget.event(.id(try RoomId("!big:example.org")), try EventId("$first:example.org"), via: [])

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html, names: MessageNames()))
        let regions = prepared.interactiveRegions.map { prepared.text(in: $0.range) }
        let pills = prepared.decorations.filter { if case .pill = $0.kind { true } else { false } }

        // Assert
        #expect(regions == ["the first message of the big room", "Message in Big Room", "Message in Big Room"])
        #expect(prepared.interactiveRegions.allSatisfy { $0.target == .mention(message) })
        #expect(pills.count == 2)
        #expect(pills.map(\.rects) == Array(prepared.interactiveRegions.dropFirst()).map(\.rects))
        #expect(prepared.text(in: prepared.fullRange) == "see the first message of the big room Message in Big Room or Message in Big Room")
    }

    /// Words over a message link that read like another conversation's message never hide where it goes: the pill that
    /// follows them names the real conversation (the hostile-input audit's A7 for message links).
    @Test func wordsThatReadLikeAnotherConversationStandBesideThePillNamingTheRealOne() throws {
        // Arrange
        let html = "<a href='https://matrix.to/#/!big:example.org/$first:example.org'>Message in Announcements</a>"

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html, names: MessageNames()))
        let pill = try #require(prepared.decorations.first { if case .pill = $0.kind { true } else { false } })
        let pillRegion = try #require(prepared.interactiveRegions.first { $0.rects == pill.rects })

        // Assert
        #expect(prepared.text(in: prepared.fullRange) == "Message in Announcements Message in Big Room")
        #expect(prepared.text(in: pillRegion.range) == "Message in Big Room")
    }

    /// A link inside a covered spoiler (the hostile-input audit's A4): a press there reaches the spoiler, never the link;
    /// once the spoiler is revealed it reaches the link. A press on a revealed spoiler's plain words reaches nothing (it
    /// selects), and of two covered spoilers one inside the other the outer is revealed first.
    @Test func aCoveredSpoilerWinsOverTheLinkInsideIt() throws {
        // Arrange
        let html = "see <span data-mx-spoiler><a href='https://evil.example/x'>tap to reveal</a> and more</span> now"
            + " <span data-mx-spoiler>outer <span data-mx-spoiler>inner</span></span>"
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))
        let link = try #require(prepared.interactiveRegions.first { if case .link = $0.target { true } else { false } })
        let spoilers = prepared.interactiveRegions.compactMap { region -> (SpoilerID, InteractiveRegion)? in
            guard case .spoiler(let id) = region.target else {
                return nil
            }
            return (id, region)
        }
        try #require(spoilers.count == 3)
        let wrapping = try #require(spoilers.first { prepared.text(in: $0.1.range).hasPrefix("tap") })
        let inner = try #require(spoilers.first { prepared.text(in: $0.1.range) == "inner" })
        let outer = try #require(spoilers.first { prepared.text(in: $0.1.range).hasPrefix("outer") })
        let onLink = try Self.middle(of: link)
        let onMore = try Self.middle(of: wrapping.1, after: link)
        let onInner = try Self.middle(of: inner.1)

        // Act
        let covered = prepared.region(at: onLink, revealed: [])
        let shown = prepared.region(at: onLink, revealed: [wrapping.0])
        let wordsShown = prepared.region(at: onMore, revealed: [wrapping.0])
        let nested = prepared.region(at: onInner, revealed: [])
        let nestedAfterOuter = prepared.region(at: onInner, revealed: [outer.0])
        let everyCovered = prepared.region(at: onLink)

        // Assert
        #expect(covered?.target == .spoiler(wrapping.0))
        #expect(everyCovered?.target == .spoiler(wrapping.0))
        #expect(shown == link)
        #expect(wordsShown == nil)
        #expect(nested?.target == .spoiler(outer.0))
        #expect(nestedAfterOuter?.target == .spoiler(inner.0))
    }

    /// The middle of `region`'s first rectangle.
    private static func middle(of region: InteractiveRegion) throws -> LayoutPoint {
        let rect = try #require(region.rects.first)
        return LayoutPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2)
    }

    /// A point of `region` to the right of `other`'s last rectangle, on the same line.
    private static func middle(of region: InteractiveRegion, after other: InteractiveRegion) throws -> LayoutPoint {
        let end = try #require(other.rects.last)
        let rect = try #require(region.rects.first { $0.maxX > end.maxX + 8 && $0.y == end.y })
        return LayoutPoint(x: (end.maxX + rect.maxX) / 2, y: end.y + end.height / 2)
    }

    /// Whether two rectangles share some area.
    private static func overlap(_ a: LayoutRect, _ b: LayoutRect) -> Bool {
        a.x < b.maxX && b.x < a.maxX && a.y < b.maxY && b.y < a.maxY
    }
}

/// The window's names for these tests: a person by their name, a message as "Message in" its conversation's name, as
/// the timeline's names say it (`TimelineMentionNames`).
private struct MessageNames: MentionNameLookup {
    /// The names.
    func name(for target: MentionTarget) -> MentionName {
        switch target {
        case .event(let room, _, _) where room.rawValue == "!big:example.org": .known(UserText("Message in Big Room"))
        case .event, .user, .room, .roomNotification: .unknown
        }
    }
}
