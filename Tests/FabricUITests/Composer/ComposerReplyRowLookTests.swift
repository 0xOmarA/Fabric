import AppKit
import FabricComponents
import FabricCore
import FabricUI
import Testing

/// Ledger A19: in the message box's reply row the quoted message read at about 2.9:1 (the system's secondary label over
/// the glass) and stood at the size of the "Replying to" line above it. The quote now has a role of its own, larger than
/// that line and readable on the box's body.
@MainActor
@Suite
struct ComposerReplyRowLookTests {
    /// The quote draws in `composerReplyQuote`: larger than the "Replying to" line, and 4.5:1 or more on the box's body
    /// over the card, light and dark.
    @Test(arguments: [DesignAppearance.light, .dark])
    func theQuoteIsReadableAndLargerThanItsLead(_ appearance: DesignAppearance) throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let quote = "Can we settle the rail order?"
        surface.replyPreview = { _ in ComposerReplyPreview(sender: UserText("Ava Chen"), quote: quote) }
        let pair = ContrastPair(.fixed(.metaText), on: [.fixed(.composerBody)], base: .card, .text, "the reply row's quote")

        // Act
        fixture.controller.beginReply(to: try EventId("$original"), thread: .main)
        let field = Self.views(in: surface.replyRow).compactMap { $0 as? NSTextField }.first { $0.stringValue == quote }
        let ratio = ContrastRules.ratio(of: pair, in: appearance)

        // Assert
        let shown = try #require(field, "no quote in the reply row")
        #expect(shown.font?.pointSize == FabricFont.font(.composerReplyQuote).pointSize)
        #expect((shown.font?.pointSize ?? 0) > ComposerReplyMetrics.titleSize)
        #expect(shown.textColor == FabricColor.color(.metaText))
        #expect(ratio >= 4.5, "the quote reads at \(ratio):1 on the box")
    }

    /// Every view under `view`.
    static func views(in view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + views(in: $0) }
    }
}
