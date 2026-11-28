import Foundation
import FabricPresentation
@testable import FabricUI
import Testing

/// N28L-4: the search page's coverage note leads with the warning sign when it says the server is out of reach or a
/// search failed, and with the shield and check only when it says how far search reached.
@Suite
struct SearchCoverageGlyphTests {
    /// Out of reach, offline and a failed server search warn; a share still being prepared and history still downloading
    /// do not; a filter that failed while results stay warns.
    @Test func theNoteWarnsOnlyWhenSomethingIsOutOfReachOrFailed() {
        // Arrange
        let now = Date(timeIntervalSince1970: 1_764_300_000)
        let calendar = Calendar(identifier: .gregorian)
        let locale = Locale(identifier: "en_US")
        func glyph(_ facts: SearchCoverageFacts, connection: SearchAccountConnection? = nil, failedFilter: Bool = false) -> SearchCoverageGlyph {
            SearchCoverageGlyph.of(SearchPageWords.coverage(facts, now: now, calendar: calendar, locale: locale, connection: connection), failedFilter: failedFilter)
        }
        let unreachable = SearchAccountConnection(server: "localhost", summary: "Can't reach localhost · Fabric will keep trying")

        // Act
        let outOfReach = glyph(SearchCoverageFacts(), connection: unreachable)
        let outOfReachWhilePreparing = glyph(SearchCoverageFacts(indexingPercent: 40), connection: unreachable)
        let failedServer = glyph(SearchCoverageFacts(server: .failed(server: "localhost")))
        let offline = glyph(SearchCoverageFacts(server: .offline(server: "localhost")))
        let preparing = glyph(SearchCoverageFacts(indexingPercent: 62))
        let failedFilter = glyph(SearchCoverageFacts(indexingPercent: 62), failedFilter: true)

        // Assert
        #expect([outOfReach, outOfReachWhilePreparing, failedServer, offline] == [.warning, .warning, .warning, .warning])
        #expect(preparing == .shield)
        #expect(failedFilter == .warning)
    }
}
