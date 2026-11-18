import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestTime
import FabricTextLayout
import FabricUI
import Testing

/// The Threads side card's list (DESIGN.md 3.9, Slack's Threads pane): it lies on the card, with no fill of the system's
/// scroll view or table, which in dark mode is a different grey from the card and its header, and its words are Lato.
@MainActor
@Suite
struct ThreadListLookTests {
    /// Loaded with no thread, the list's scroll view and table draw nothing of their own, and the empty line "This room
    /// has no threads." is Lato at the body's 15 pt in `metaText`, never the system font.
    @Test func emptyThreadsListLiesOnTheCardInLato() throws {
        // Arrange
        let threads = ThreadListViewController(scheduler: NoFrames(), locale: Locale(identifier: "en_US_POSIX"), rows: Self.services(), clock: ManualClock()) { _ in }

        // Act
        let view = threads.view
        let scroll = try #require(view.subviews.compactMap { $0 as? NSScrollView }.first)
        let empty = try #require(view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == AppCopy.noThreads })

        // Assert
        #expect(!scroll.drawsBackground)
        #expect(threads.table.backgroundColor.alphaComponent == 0 && threads.table.style == .plain)
        #expect(empty.font?.familyName == "Lato" && empty.font?.pointSize == 15, "\(String(describing: empty.font))")
    }
}

extension ThreadListLookTests {
    /// The Threads tab's row services over a fresh text layout and no pictures, for an account of the scene's.
    static func services() -> ThreadsTabRowServices {
        let room = try! RoomId("!room0:fabric.test")
        return ThreadsTabRowServices(
            account: try! AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
            textLayout: TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .standard), people: nil, room: { _ in room })
    }
}

/// A scheduler that never runs a frame: the list is only loaded.
@MainActor
private final class NoFrames: FrameScheduling {
    /// Never runs the client.
    func requestFrame(for client: any FrameClient) {}
}
