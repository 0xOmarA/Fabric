import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestTime
import FabricTextLayout
import FabricUI
import Testing

/// The Threads tab's list (DESIGN.md C54, Slack's Threads view): it lies on its own opaque field, Slack's grey, with no
/// fill of the system's scroll view or table, which in dark mode is a different grey; its words are Lato; and a card's
/// people line and times say them as Slack's do.
@MainActor
@Suite
struct ThreadListLookTests {
    /// Before its first read the list's scroll view and table draw nothing of their own, and the tab shows no empty
    /// state: it never says a room has no threads before it knows.
    @Test func threadsListLiesOnTheCardAndSaysNothingBeforeItsFirstRead() throws {
        // Arrange
        let threads = ThreadListViewController(scheduler: NoFrames(), locale: Locale(identifier: "en_US_POSIX"), rows: Self.services(), clock: ManualClock()) { _ in }

        // Act
        let view = threads.view
        let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)

        // Assert
        #expect(view.isOpaque)
        #expect(!scroll.drawsBackground)
        #expect(threads.table.backgroundColor.alphaComponent == 0 && threads.table.style == .plain)
        #expect(threads.emptyState == nil)
    }

    /// A failed read replaces the wait with a weather line and offers one retry for a transient failure.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func failedReadShowsWeatherBeforeTheTabBecomesReady(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let threads = ThreadListViewController(
            scheduler: NoFrames(), locale: Locale(identifier: "en_US_POSIX"), rows: Self.services(), clock: ManualClock()) { _ in }
        let view = threads.view
        let size = CGSize(width: 400, height: 300)
        let wasWaiting = threads.showsNothingYet

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { variant in
            view.appearance = NSAppearance(named: variant.appearance)
            view.frame.size = size
            threads.applyReadState(.failed(.busy))
            return view
        })
        let recoverable = try #require(threads.readFailure)
        let ready = !threads.showsNothingYet
        threads.applyReadState(.failed(.corrupt))
        let fatal = try #require(threads.readFailure)

        // Assert
        #expect(wasWaiting && ready)
        #expect(bitmap.pixelsHigh == 600)
        #expect(recoverable.retry?.title == L10n.pinsTabTryAgain())
        #expect(recoverable.frame.width > 0 && recoverable.contentHeight > 0)
        #expect(fatal.sentence.stringValue == L10n.threadsTabReadFailed())
        #expect(fatal.retry == nil)
        #expect(threads.emptyState == nil && threads.skeleton == nil)
        #expect(view.subviews.filter { $0 is InlineNoticeView }.count == 1)
    }

    /// A card's people line names everyone up to three, "you" last when the account took part, the user ID of a member
    /// with no name; past three, the first two names and how many more (Slack's "derek, Mary Clare, and 11 others"); and
    /// "Just you" when the account took part alone, as Slack's Threads view says it.
    @Test func aCardsPeopleLineNamesUpToThreeThenCountsTheRest() throws {
        // Arrange
        let locale = Locale(identifier: "en_US")
        let person = { (local: String, name: String?) in ThreadReplier(user: try! UserId("@\(local):fabric.test"), name: name.map { UserText($0) }) }
        let ava = person("ava", "Ava Chen")
        let ben = person("ben", "Ben Ortiz")
        let cy = person("cy", "Cy Park")
        let dee = person("dee", "Dee Ray")
        let eve = person("eve", nil)

        // Act
        let one = ThreadsTabWords.people([ava], withYou: true, locale: locale)
        let two = ThreadsTabWords.people([ava, ben], withYou: false, locale: locale)
        let three = ThreadsTabWords.people([ava, ben], withYou: true, locale: locale)
        let five = ThreadsTabWords.people([ava, ben, cy, dee], withYou: true, locale: locale)
        let four = ThreadsTabWords.people([ava, ben, cy, dee], withYou: false, locale: locale)
        let unnamed = ThreadsTabWords.people([eve], withYou: false, locale: locale)
        let alone = ThreadsTabWords.people([], withYou: true, locale: locale)

        // Assert
        #expect(one == "Ava Chen and you")
        #expect(two == "Ava Chen and Ben Ortiz")
        #expect(three == "Ava Chen, Ben Ortiz, and you")
        #expect(five == "Ava Chen, Ben Ortiz, and 3 others")
        #expect(four == "Ava Chen, Ben Ortiz, and 2 others")
        #expect(unnamed == "@eve:fabric.test")
        #expect(alone == L10n.threadsTabPeopleJustYou() && alone == "Just you")
    }

    /// A card's head draws Slack's glyph before a room's name in its 12 pt box: the hash of a room anyone may join, the
    /// padlock of one people must be invited to, as template images in the name's ink; a direct conversation has none.
    @Test func aCardsHeadMarksARoomWithItsHashOrPadlock() throws {
        // Arrange
        let side = ActivityCardGeometry.threadHeadingGlyphSide

        // Act
        let open = try #require(ThreadListViewController.headGlyph(of: .room(.open)))
        let closed = try #require(ThreadListViewController.headGlyph(of: .room(.closed)))
        let person = ThreadListViewController.headGlyph(of: .person)

        // Assert
        #expect(side == 12)
        #expect(open.size == CGSize(width: side, height: side) && open.isTemplate)
        #expect(closed.size.height == side && closed.size.width < side && closed.isTemplate)
        #expect(person == nil)
    }

    /// A card's time by the thread pane's rule, as Slack's Threads view says it: "Just now", minutes within the hour,
    /// then the day and the time, never hours ago.
    @Test func aCardsTimeSaysMinutesWithinTheHourThenTheDay() throws {
        // Arrange
        let locale = Locale(identifier: "en_US_POSIX")
        let now = ServerInstant(milliseconds: 1_765_000_020_000 / 60_000 * 60_000 + 40_000)
        let today = try DayStamp(year: 2026, month: 12, day: 6)
        let yesterday = try DayStamp(year: 2026, month: 12, day: 5)
        let cases: [(Int64, DayStamp)] = [(30, today), (8 * 60, today), (59 * 60, today), (60 * 60, today), (5 * 3_600, yesterday)]

        // Act
        let words: [String] = cases.map { seconds, day in
            let instant = ServerInstant(milliseconds: now.milliseconds - seconds * 1_000)
            let shown = ThreadListViewController.cardTime(of: instant, time: "4:03 AM", day: day, now: now, today: .known(today), locale: locale)
            return shown.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
        }

        // Assert
        #expect(words == ["Just now", "8 minutes ago", "59 minutes ago", "Today at 4:03 AM", "Yesterday at 4:03 AM"], "\(words)")
    }
}

extension ThreadListLookTests {
    /// The Threads tab's row services over a fresh text layout and no pictures, for an account of the scene's.
    static func services() -> ThreadsTabRowServices {
        let room = try! RoomId("!room0:fabric.test")
        return ThreadsTabRowServices(
            account: try! AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
            textLayout: TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .standard), people: nil, room: { _ in room },
            title: { "Threads" }, now: { MacClock.reference })
    }
}

/// Keeps frame-driven models still while tests inspect the state at construction.
@MainActor
final class NoFrames: FrameScheduling {
    /// Never runs the client.
    func requestFrame(for client: any FrameClient) {}
}
