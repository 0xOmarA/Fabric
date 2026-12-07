import AppKit
import Testing

@testable import FabricUI

/// Slack's rail lights no tab while its search page covers the list, and lights the list's tab again once it goes.
@MainActor
@Suite
struct RailSearchUnlitTests {
    /// Mistake: Home kept lit under the search page, the chosen tab forgotten while unlit, or a tab chosen while unlit
    /// drawn lit.
    @Test func noTabIsLitWhileTheChosenTabIsNotShownAndItComesBackAfter() {
        // Arrange
        let rail = RailView()
        rail.choose(.home)
        let lit = { rail.tabTiles.filter(\.isChosen).map(\.kind) }

        // Act
        rail.litsChosenTab = false
        let underSearch = lit()
        rail.choose(.directMessages)
        let chosenUnderSearch = lit()
        let remembered = rail.chosenTab
        rail.litsChosenTab = true
        let after = lit()

        // Assert
        #expect(underSearch.isEmpty)
        #expect(chosenUnderSearch.isEmpty)
        #expect(remembered == .directMessages)
        #expect(after == [.tab(.directMessages)])
    }
}
