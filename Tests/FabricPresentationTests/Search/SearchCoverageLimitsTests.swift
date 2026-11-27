import FabricCore
import FabricPresentation
import FabricSearch
import FabricStore
import Testing

/// The incomplete conversations the coverage note's Show Conversations lists (C4: complete, never a sample; the owner's
/// report 12 of 2026-11-22). Each test names the mistake it fails on.
@Suite
struct SearchCoverageLimitsTests {
    /// Mistake: the list cut to a sample (it held the first twenty), so an account of hundreds of conversations lists
    /// only some of those whose messages were not searched.
    @Test func everyIncompleteConversationIsListedWithItsLimit() throws {
        // Arrange
        let rooms = try (0..<45).map { try RoomId("!short\($0):example.org") }
        let report = SearchCoverageReport(
            searched: 300,
            incomplete: rooms.enumerated().map { index, room in
                SearchConversationCoverage(
                    room: room, history: .gapsRemain, searchedBack: index.isMultiple(of: 3) ? .nothing : nil, waitingForKeys: index + 1, queued: 0,
                    unreadable: 0, cut: 0)
            }, preparing: nil)

        // Act
        let limits = SeamResultsSource.limits(of: report)

        // Assert
        #expect(limits.map(\.room) == rooms)
        #expect(limits[0].limit == .waitingForKeys(messages: 1), "waiting wins over history not downloaded (lead, 2026-11-27)")
        #expect(limits[1].limit == .waitingForKeys(messages: 2))
        #expect(limits[44].limit == .waitingForKeys(messages: 45))
    }
}
