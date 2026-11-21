import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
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
        #expect(view.subviews.filter { $0 is InlineErrorLineView }.count == 1)
    }

    /// A card's people line names everyone up to three, "you" last when the account took part, the user ID of a member
    /// with no name; past three, the first two names and how many more (Slack's "derek, Mary Clare, and 11 others").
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

        // Assert
        #expect(one == "Ava Chen and you")
        #expect(two == "Ava Chen and Ben Ortiz")
        #expect(three == "Ava Chen, Ben Ortiz, and you")
        #expect(five == "Ava Chen, Ben Ortiz, and 3 others")
        #expect(four == "Ava Chen, Ben Ortiz, and 2 others")
        #expect(unnamed == "@eve:fabric.test")
    }

    /// A card's time as Slack's Threads view says it: "now" within the minute, then minutes, hours, days, months of 30
    /// days and years ago, each counted down to the whole unit ("7 days ago", never "1 week ago").
    @Test func aCardsTimeSaysHowLongAgoInTheLargestWholeUnit() {
        // Arrange
        let locale = Locale(identifier: "en_US_POSIX")
        let now = MacClock.reference
        let ago: (Int64) -> ServerInstant = { seconds in ServerInstant(milliseconds: now.milliseconds - seconds * 1_000) }
        let minute: Int64 = 60
        let hour: Int64 = 3_600
        let day: Int64 = 86_400
        let spans: [Int64] = [30, minute, 8 * minute, 3 * hour, 7 * day, 65 * day, 800 * day]

        // Act
        let words: [String] = spans.map { span in ThreadListViewController.cardTime(of: ago(span), now: now, locale: locale) }
        let future = ThreadListViewController.cardTime(of: ago(-90), now: now, locale: locale)

        // Assert
        #expect(words == ["now", "1 minute ago", "8 minutes ago", "3 hours ago", "7 days ago", "2 months ago", "2 years ago"], "\(words)")
        #expect(future == "now")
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

/// A scheduler that never runs a frame: the list is only loaded.
@MainActor
private final class NoFrames: FrameScheduling {
    /// Never runs the client.
    func requestFrame(for client: any FrameClient) {}
}
