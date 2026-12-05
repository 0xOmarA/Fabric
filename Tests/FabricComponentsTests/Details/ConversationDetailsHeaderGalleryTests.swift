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

    /// Changing the close inset, pill height, or tab pitch breaks the sheet alignment; the chosen tab reaches the hairline,
    /// so its underline (the 2 pt above it) is part of the tab (B-118).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func tabsAndActionsKeepTheirMeasuredTargets(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let title = NSTextField(labelWithString: "Trail Planning")
        let close = NSButton()
        let avatar = NSView()
        let first = NSButton(title: "About", target: nil, action: nil)
        let second = NSButton(title: "Members", target: nil, action: nil)
        let favourite = NSButton()
        let notifications = NSButton()
        let header = ConversationDetailsHeader(title: title, close: close)
        [title, close, avatar, favourite, notifications, first, second].forEach(header.addSubview)
        let content = ConversationDetailsHeaderContent(
            leading: .avatar(avatar), pills: [.init(favourite, width: 40), .init(notifications, width: 100)],
            tabs: [.init(first, width: 35), .init(second, width: 65)], selectedTab: 1)

        // Act
        let height = ConversationDetailsHeaderContent.height(hasPills: true, hasTabs: true)
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 580, height: height), appearance: appearance) { _ in
            header.frame.size = CGSize(width: 580, height: height)
            header.layoutHeader(content, divider: .separatorColor, selection: .controlAccentColor)
            return header
        })

        // Assert
        #expect(bitmap.pixelsHigh == 266)
        #expect(close.frame == CGRect(x: 529, y: 22, width: 28, height: 28))
        #expect(avatar.frame == CGRect(x: 28, y: 22, width: 28, height: 28))
        #expect(favourite.frame == CGRect(x: 28, y: 61, width: 40, height: 28))
        #expect(notifications.frame == CGRect(x: 76, y: 61, width: 100, height: 28))
        #expect(first.frame == CGRect(x: 28, y: 100, width: 35, height: 32))
        #expect(second.frame == CGRect(x: 89.5, y: 100, width: 65, height: 32))
        #expect(second.frame.maxY == height - ConversationDetailsHeaderMetrics.hairline)
        #expect(second.frame.midY == first.frame.midY && first.frame.midY == 116)
    }

    /// A pushed page must hide the room actions and keep Back in the title row.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func pushedPageReplacesTheRoomControls(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let title = NSTextField(labelWithString: "A person")
        let close = NSButton()
        let back = NSButton()
        let unavailable = NSButton()
        let header = ConversationDetailsHeader(title: title, close: close)
        [title, close, back, unavailable].forEach(header.addSubview)
        let content = ConversationDetailsHeaderContent(leading: .back(back))

        // Act
        let height = ConversationDetailsHeaderContent.height(hasPills: false, hasTabs: false)
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 580, height: height), appearance: appearance) { _ in
            header.frame.size = CGSize(width: 580, height: height)
            header.layoutHeader(content, divider: .separatorColor, selection: .controlAccentColor)
            return header
        })

        // Assert
        #expect(bitmap.pixelsHigh == 122)
        #expect(unavailable.isHidden)
        #expect(!back.isHidden)
        #expect(back.frame == CGRect(x: 20, y: 22, width: 28, height: 28))
        #expect(title.frame.minX == 54)
    }
}
