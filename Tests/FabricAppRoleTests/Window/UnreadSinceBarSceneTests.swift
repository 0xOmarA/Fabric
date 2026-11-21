import AppKit
import FabricComponents
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// R10's bar in the real window ("330 new messages since …" with Mark as Read, the lead's decisions of 2026-11-17): a
/// conversation chosen in the list with unread messages shows the bar from the first update that shows its rows, and
/// opening it marks nothing read; Mark as Read on the bar and Escape in the transcript each mark it read through the
/// account, as Conversation › Mark as Read does, so the list stops counting it, and the bar and the New line go.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct UnreadSinceBarSceneTests {
    /// Chosen in the list, every update that shows the conversation's rows shows the bar with 330 and the time Alice's
    /// first unread message was sent; after it settles the list still counts the conversation unread.
    @Test func theBarShowsFromTheFirstUpdateAndOpeningMarksNothingRead() async throws {
        // Arrange
        let open = try await OpensAtFirstUnreadTests.launchWithThreePagesUnread()
        let timeline = open.window.timeline
        let words = BarWords()
        timeline.onApplied = {
            guard open.session.shownRoom == OpensAtFirstUnreadTests.room, !timeline.displayed.isEmpty else {
                return
            }
            words.shown.append(timeline.unreadBar.isHidden ? nil : timeline.unreadBar.words.stringValue)
        }

        // Act
        open.session.open(OpensAtFirstUnreadTests.room, origin: .keyboard)
        await open.scene.settle { words.shown.last != nil }
        _ = await open.scene.rest()
        let since = timeline.model?.unreadSince
        let stillUnread = OpensAtFirstUnreadTests.counted(open, OpensAtFirstUnreadTests.room)
        let shown = words.shown
        await open.close()

        // Assert
        #expect(!shown.isEmpty)
        #expect(shown.allSatisfy { $0?.hasPrefix("330 new messages since ") == true }, "\(shown)")
        #expect(since == UnreadSince(count: 330, atLeast: false, firstSent: ServerInstant(milliseconds: 1_700_000_200_000)))
        #expect(stillUnread)
    }

    /// Mark as Read on the bar and Escape in the transcript each mark the conversation read: the list stops counting it,
    /// and the bar and the New line are gone.
    @Test(arguments: [MarkReadPress.barButton, .escape])
    func markingReadFromTheBarOrEscapeClearsTheCountTheBarAndTheLine(_ press: MarkReadPress) async throws {
        // Arrange
        let open = try await OpensAtFirstUnreadTests.launchWithThreePagesUnread()
        let timeline = open.window.timeline
        open.session.open(OpensAtFirstUnreadTests.room, origin: .keyboard)
        await open.scene.settle { !timeline.unreadBar.isHidden }
        _ = await open.scene.rest()

        // Act
        switch press {
        case .barButton: timeline.unreadBar.markRead.performClick(nil)
        case .escape: timeline.table.cancelOperation(nil)
        }
        let cleared = await open.scene.settleEnding { !OpensAtFirstUnreadTests.counted(open, OpensAtFirstUnreadTests.room) }
        _ = await open.scene.rest()
        let barShown = !timeline.unreadBar.isHidden
        let line = timeline.displayed.contains { $0.content == .readMarker }
        await open.close()

        // Assert
        #expect(cleared == .held)
        #expect(!barShown)
        #expect(!line)
    }

    /// The bar's words at each update, nil while it was not shown.
    @MainActor
    final class BarWords {
        /// In order.
        var shown: [String?] = []
    }

    /// How Mark as Read is pressed.
    enum MarkReadPress: Sendable, CustomStringConvertible {
        /// The bar's button.
        case barButton
        /// Escape in the transcript with no message chosen.
        case escape

        /// Its name.
        var description: String {
            switch self {
            case .barButton: "the bar's Mark as Read"
            case .escape: "Escape"
            }
        }
    }
}
