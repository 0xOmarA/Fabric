import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestTime
import FabricTextLayout
import FabricUI
import Testing

/// The Threads tab's list (DESIGN.md C54, Slack's Threads view): it lies on its own opaque field, Slack's grey, with no
/// fill of the system's scroll view or table, which in dark mode is a different grey; its words are Lato; and a card's
/// people line says them as Slack's does.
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
}

extension ThreadListLookTests {
    /// The Threads tab's row services over a fresh text layout and no pictures, for an account of the scene's.
    static func services() -> ThreadsTabRowServices {
        let room = try! RoomId("!room0:fabric.test")
        return ThreadsTabRowServices(
            account: try! AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
            textLayout: TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .standard), people: nil, room: { _ in room },
            title: { "Threads" })
    }
}

/// A scheduler that never runs a frame: the list is only loaded.
@MainActor
private final class NoFrames: FrameScheduling {
    /// Never runs the client.
    func requestFrame(for client: any FrameClient) {}
}
