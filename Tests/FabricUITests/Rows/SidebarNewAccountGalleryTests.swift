import AppKit
import FabricUI
import Testing

/// C38 is the state inside the actual list and card, with the surfaces' native actions.
@MainActor
struct SidebarNewAccountGalleryTests {
    @Test(arguments: DesignAppearance.allCases)
    func theEmptyAccountListAndCardShareTheirFirstConversationActions(appearance: DesignAppearance) throws {
        // Arrange
        var opened: [String] = []
        let actions = [
            StateAction(title: "New Message") { opened.append("new message") },
            StateAction(title: "Browse Public Rooms") { opened.append("browse") },
        ]
        let list = SidebarNewAccountState.list(actions: actions, appearance: appearance)
        let card = SidebarNewAccountState.card(actions: actions, appearance: appearance)

        // Act
        for view in [list, card] as [NSView] {
            view.appearance = NSAppearance(named: appearance.name)
            view.layoutSubtreeIfNeeded()
            _ = try GalleryRenderer.bitmap(of: view)
        }
        let illustration = try #require(list.subviews.compactMap { $0 as? NSImageView }.first)
        let listTitle = try #require(list.subviews.compactMap { $0 as? NSTextField }.first)
        let body = try #require(card.bodyLabel)
        let listText = try AttributedString(listTitle.attributedStringValue, including: \.appKit)
        let cardText = try AttributedString(body.attributedStringValue, including: \.appKit)
        let listFont = listText.runs.first?[AttributeScopes.AppKitAttributes.FontAttribute.self]
        let bodyFont = cardText.runs.first?[AttributeScopes.AppKitAttributes.FontAttribute.self]

        // Assert
        #expect(list.symbol == .bubbleLeftAndBubbleRight)
        #expect(illustration.image?.size == FabricSymbol.image(SymbolUse(.bubbleLeftAndBubbleRight, 28))?.size)
        #expect(listTitle.stringValue == "No Conversations")
        #expect(listFont?.pointSize == 15)
        #expect(bodyFont?.pointSize == 13)
        #expect(list.buttons.map(\.title) == ["New Message", "Browse Public Rooms"])
        #expect(card.buttons.map(\.title) == list.buttons.map(\.title))
        list.buttons.first?.performClick(nil)
        card.buttons.last?.performClick(nil)
        #expect(opened == ["new message", "browse"])
    }
}
