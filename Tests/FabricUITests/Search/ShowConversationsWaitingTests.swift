import AppKit
import FabricCore
import FabricPresentation
import FabricSearch
import FabricStore
import FabricUI
import Foundation
import Testing

/// Show Conversations while history is still arriving (the owner's report 12 of 2026-11-22; the lead's rule of
/// 2026-11-27): a conversation holding messages that wait for their keys stands in the "can't be read yet" group, under
/// its help line, also when its older history is still downloading. Waiting wins: the person can do something about it,
/// and the help line says what.
@MainActor
struct ShowConversationsWaitingTests {
    /// "Locked plans" has history still to download and four messages waiting for their keys; "Open plans" only has history
    /// still to download. Locked plans gets the waiting limit and stands after the waiting header and its help line; Open
    /// plans stands under Still Downloading. Fails if the history's limit wins for Locked plans (develop 761f9f35fe, H24).
    @Test func aConversationWaitingForKeysStandsUnderTheWaitingHelpEvenWhileItsHistoryDownloads() throws {
        // Arrange
        let locked = try RoomId("!locked:example.org")
        let open = try RoomId("!open:example.org")
        let instant = ServerInstant(milliseconds: 1_763_900_000_000)
        let report = SearchCoverageReport(
            searched: 3,
            incomplete: [
                SearchConversationCoverage(
                    room: locked, history: .gapsRemain, searchedBack: .notDownloaded(back: instant), waitingForKeys: 4, queued: 0, unreadable: 0, cut: 0),
                SearchConversationCoverage(
                    room: open, history: .gapsRemain, searchedBack: .back(to: instant), waitingForKeys: 0, queued: 0, unreadable: 0, cut: 0),
            ], preparing: nil)
        let names = [locked: "Locked plans", open: "Open plans"]
        let calendar = Calendar(identifier: .gregorian)
        let locale = Locale(identifier: "en_US")

        // Act
        let limits = SeamResultsSource.limits(of: report)
        let menu = SearchCoverageMenu.make(
            limits.map { SearchIncompleteConversation(room: $0.room, name: names[$0.room] ?? "", limit: $0.limit) },
            remedies: UndecryptableRemedies(thisMac: .unverified, keyStorage: true), now: Date(timeIntervalSince1970: 1_764_000_000),
            calendar: calendar, locale: locale, target: nil, action: #selector(NSResponder.noResponder(for:)))
        let titles = menu.items.map(\.title)

        // Assert
        #expect(limits.first { $0.room == locked }?.limit == .waitingForKeys(messages: 4))
        let downloading = try #require(titles.firstIndex(of: "Still Downloading"), "\(titles)")
        let waiting = try #require(titles.firstIndex(of: "Can't Be Read Yet"), "\(titles)")
        let help = try #require(titles.firstIndex(of: "Verify this Mac or enter your recovery key to read them."), "\(titles)")
        let lockedItem = try #require(titles.firstIndex(of: "Locked plans"), "\(titles)")
        let openItem = try #require(titles.firstIndex(of: "Open plans"), "\(titles)")
        #expect(waiting < help && help < lockedItem, "\(titles)")
        #expect(downloading < openItem && openItem < waiting, "\(titles)")
    }
}
