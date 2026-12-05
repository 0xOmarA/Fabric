import AppKit
import FabricComponents
import Testing

/// The measured header variants used on the details sheet and its pushed pages.
@MainActor
struct ConversationDetailsHeaderGalleryTests {
    /// The title starts where Slack's does after the room's symbol: 21 pt in after the number sign, 20 pt after the
    /// narrower padlock, clear of either.
    @Test(arguments: [true, false])
    func roomTitleStartsAtSlacksAdvanceAfterItsSymbol(isPublic: Bool) {
        // Arrange
        let title = NSTextField(labelWithString: "Design review")
        let close = NSButton()
        let glyph = NSImageView()
        let header = ConversationDetailsHeader(title: title, close: close)
        [title, close, glyph].forEach(header.addSubview)
        let width: CGFloat = isPublic ? 17 : 15
        let content = ConversationDetailsHeaderContent(leading: .roomGlyph(.init(glyph, width: width), height: 22, isPublic: isPublic))

        // Act
        header.layoutHeader(content, divider: .separatorColor, selection: .controlAccentColor)

        // Assert
        let advance = isPublic ? ConversationDetailsHeaderMetrics.numberAdvance : ConversationDetailsHeaderMetrics.lockAdvance
        #expect(title.frame.minX == ConversationDetailsHeaderMetrics.inset + advance && title.frame.minX > glyph.frame.maxX)
        #expect(title.frame.maxX <= close.frame.minX - ConversationDetailsHeaderMetrics.closeGap)
    }
}
