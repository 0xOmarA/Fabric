import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// A chosen search result's conversation shows only once it can show whole (the empty transcript and the placeholder
/// before the draft, 2026-12-06): the choice itself takes effect at once, the results stay as they were until the
/// conversation's reads are in or a bound passes, and Escape or another choice supersedes a held one.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchRevealHoldTests {
    /// Opens a 1440 pt window over two rooms and searches "message", which matches messages in both.
    private static func searching() async throws -> (open: OpenWindow, search: WindowSearch) {
        let open = try await OpenWindow.launch(rooms: 2, messages: 2)
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.page.cards.count == 4 }
        return (open, search)
    }

    /// The conversation is the window's at once (a preview, not chosen in the list), while the results stay alone; it
    /// shows beside them once its first read and draft read are in, with its rows.
    @Test func aChosenResultShowsBesideTheResultsOnceItsReadsAreIn() async throws {
        // Arrange
        let (open, search) = try await Self.searching()
        let card = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })

        // Act
        await open.scene.settled { search.page.choose(card.result.record.event) }
        let atOnce = (open.session.shownRoom, search.holdsChosenResult, search.presenter.arrangement)
        await open.scene.settle { search.presenter.chosen }
        let shown = (search.holdsChosenResult, search.presenter.arrangement, open.window.timeline.displayed.isEmpty, open.window.pane.composer?.draftRestored)
        await open.close()

        // Assert
        #expect(atOnce.0 == open.rooms[1])
        #expect(atOnce.1)
        #expect(atOnce.2 == .resultsOnly)
        #expect(!shown.0)
        #expect(shown.1 == .beside)
        #expect(!shown.2)
        #expect(shown.3 == true)
    }

    /// A second result chosen while the first is held replaces it: the second conversation is the one that shows.
    @Test func anotherChoiceSupersedesAHeldResult() async throws {
        // Arrange
        let (open, search) = try await Self.searching()
        let first = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })
        let second = try #require(search.page.cards.first { $0.result.record.room == open.rooms[0] })

        // Act
        await open.scene.settled {
            search.page.choose(first.result.record.event)
            search.page.choose(second.result.record.event)
        }
        let held = search.holdsChosenResult
        await open.scene.settle { search.presenter.chosen }
        let shown = (open.session.shownRoom, open.window.timeline.model?.room, search.holdsChosenResult)
        await open.close()

        // Assert
        #expect(held)
        #expect(shown.0 == open.rooms[0])
        #expect(shown.1 == open.rooms[0])
        #expect(!shown.2)
    }

    /// Escape while a result is held closes the results as before, and nothing shows beside them afterwards.
    @Test func escapeDropsAHeldResult() async throws {
        // Arrange
        let (open, search) = try await Self.searching()
        let card = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })

        // Act
        await open.scene.settled {
            search.page.choose(card.result.record.event)
            search.page.document.cancelOperation(nil)
        }
        let dropped = (search.isOpen, search.holdsChosenResult)
        _ = await open.scene.rest()
        let after = (search.isOpen, search.presenter.chosen)
        await open.close()

        // Assert
        #expect(!dropped.0)
        #expect(!dropped.1)
        #expect(!after.0)
        #expect(!after.1)
    }

    /// The hold is bounded on the window's clock: a sleeper as far ahead as the bound waits while the result is held.
    @Test func aHeldResultWaitsNoLongerThanItsBound() async throws {
        // Arrange
        let (open, search) = try await Self.searching()
        let card = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })

        // Act
        await open.scene.settled { search.page.choose(card.result.record.event) }
        let held = search.holdsChosenResult
        await open.scene.waitForSleeper(ahead: MainWindowController.searchCurtainBound)
        await open.scene.settle { search.presenter.chosen }
        await open.close()

        // Assert
        #expect(held)
    }

    /// A result chosen while another's conversation shows beside the results pictures that one over the card until the
    /// new conversation's first screen and draft are in, then the picture lifts.
    @Test func aPreviewStaysPicturedUntilTheNextResultIsWhole() async throws {
        // Arrange
        let (open, search) = try await Self.searching()
        let first = try #require(search.page.cards.first { $0.result.record.room == open.rooms[1] })
        let second = try #require(search.page.cards.first { $0.result.record.room == open.rooms[0] })
        await open.scene.settled { search.page.choose(first.result.record.event) }
        await open.scene.settle { search.presenter.chosen && !open.window.paneCurtainShows }

        // Act
        await open.scene.settled { search.page.choose(second.result.record.event) }
        let pictured = (open.window.paneCurtainShows, search.presenter.arrangement, open.session.shownRoom)
        await open.scene.settle { !open.window.paneCurtainShows }
        let lifted = (open.window.timeline.model?.room, open.window.timeline.displayed.isEmpty, open.window.pane.composer?.draftRestored)
        await open.close()

        // Assert
        #expect(pictured.0)
        #expect(pictured.1 == .beside)
        #expect(pictured.2 == open.rooms[0])
        #expect(lifted.0 == open.rooms[0])
        #expect(!lifted.1)
        #expect(lifted.2 == true)
    }
}
