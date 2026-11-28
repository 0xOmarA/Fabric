import AppKit
import FabricComponents
import Testing

/// C-433: the results page's link text is one Accessibility element, so each of its links is an action of it named by
/// the link's words, and performing one follows that link exactly as a click does.
///
/// Breakage (develop 630535c07a, before the fix): the coverage note "Some conversations can't be searched yet. Show
/// Conversations" had no action and no child, so VoiceOver and every Accessibility client could not reach Show
/// Conversations or Try Again.
@MainActor
struct SearchLinkAccessibilityTests {
    /// Two links give two actions in reading order; the second follows the second link only.
    @Test
    func eachLinkIsAnActionNamedByItsWords() throws {
        // Arrange
        let text = SearchLinkTextView()
        let words = "Some conversations can't be searched yet. Show Conversations or Try Again"
        let shown = NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: 13)])
        let show = (words as NSString).range(of: "Show Conversations")
        let again = (words as NSString).range(of: "Try Again")
        text.show(shown, links: [
            SearchTextLink(range: show, link: "fabric-search:show-conversations"),
            SearchTextLink(range: again, link: "fabric-search:try-again"),
        ])
        text.frame = CGRect(x: 0, y: 0, width: 520, height: 40)
        var followed: [String] = []
        text.followed = { followed.append($0) }

        // Act
        let actions = text.accessibilityCustomActions() ?? []
        let names = actions.map(\.name)
        let handler = try #require(actions.last?.handler)
        let performed = handler()

        // Assert
        #expect(names == ["Show Conversations", "Try Again"])
        #expect(performed)
        #expect(followed == ["fabric-search:try-again"])
    }

    /// Text without links offers no action.
    @Test
    func textWithoutLinksOffersNoAction() {
        // Arrange
        let text = SearchLinkTextView()
        text.show(NSAttributedString(string: "Showing results for design"), links: [])

        // Act
        let actions = text.accessibilityCustomActions()

        // Assert
        #expect(actions == nil)
    }
}
