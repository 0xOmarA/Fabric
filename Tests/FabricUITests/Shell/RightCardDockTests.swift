import AppKit
import FabricComponents
import FabricCore
import Testing

@testable import FabricUI

/// A right card that docks full height (Slack's Keyboard Shortcuts pane) stands apart from the conversation card in
/// Slack's container: a gutter of field between them, each card closed and rounded on its own, and the docked card's
/// dark rim drawn over its own fill.
@MainActor
struct RightCardDockTests {
    /// Docking parts the cards by the gutter and rounds both, and undocking joins them again.
    @Test func aDockedRightCardStandsApartFromTheConversation() throws {
        // Arrange
        let (shell, window) = ShellIncreaseContrastTests.shell(.dark, options: .fixed(.standard))
        defer { window.close() }
        let field = shell.field

        // Act
        shell.rightCardDocks = true
        shell.view.layoutSubtreeIfNeeded()
        let conversation = shell.conversationCard.card.convert(shell.conversationCard.card.bounds, to: field)
        let right = shell.rightCard.card.convert(shell.rightCard.card.bounds, to: field)
        let docked = (conversation: shell.conversationCard.card.placement, right: shell.rightCard.card.placement)
        shell.rightCardDocks = false
        shell.view.layoutSubtreeIfNeeded()
        let joined = shell.rightCard.card.placement

        // Assert
        #expect(right.minX - conversation.maxX == FabricMetric[.cardGutter])
        #expect(right.maxY == conversation.maxY)
        #expect(docked.conversation.isTrailingPane)
        #expect(docked.right.standsApart && docked.right.isLeadingPane && docked.right.follows == .field)
        #expect(!joined.standsApart && !joined.isLeadingPane && joined.follows == .card)
    }

    /// The docked card's rim is the container rim over the card's own fill, opaque, as Slack's pane border draws.
    @Test func aDockedRightCardDrawsItsRimOverItsFill() throws {
        // Arrange
        let (shell, window) = ShellIncreaseContrastTests.shell(.dark, options: .fixed(.standard))
        defer { window.close() }
        let expected = FabricColor.resolved(.containerRim, in: .dark).over(FabricColor.resolved(.cardBackground, in: .dark))

        // Act
        shell.rightCardDocks = true
        shell.view.layoutSubtreeIfNeeded()
        let stroke = try #require(ShellIncreaseContrastTests.edgeStroke(of: shell.rightCard.card))

        // Assert
        #expect(ShellIncreaseContrastTests.same(stroke.colour, expected))
    }
}
