import AppKit
import FabricCore
import FabricPresentation
import FabricUI
import Testing

/// C-433: the Show Conversations menu's line under "Can't Be Read Yet" offers only what the account can do, as the
/// transcript's unreadable rows do.
///
/// Breakage (develop 630535c07a, before the fix): the line always read "Verify this Mac or enter your recovery key to
/// read them.", also on an account whose sidebar says "Recovery isn't set up" and that has no other device.
struct SearchCoverageWaitingHelpTests {
    /// Each standing of this Mac and its key storage gives its own line; neither remedy offers none.
    @Test(arguments: [
        (UndecryptableRemedies(thisMac: .unverified, keyStorage: true), "Verify this Mac or enter your recovery key to read them."),
        (UndecryptableRemedies(thisMac: .unverified, keyStorage: false), "Verify this Mac with another of your devices to read them."),
        (UndecryptableRemedies(thisMac: .verified, keyStorage: true), "Enter your recovery key to read them."),
        (UndecryptableRemedies(thisMac: .unknown, keyStorage: true), "Enter your recovery key to read them."),
        (UndecryptableRemedies(thisMac: .verified, keyStorage: false), "They'll be searched if their keys reach this Mac."),
        (UndecryptableRemedies(thisMac: .unknown, keyStorage: false, noKeyStorage: true), "They'll be searched if their keys reach this Mac."),
        (UndecryptableRemedies.unknown, "They'll be searched if their keys reach this Mac."),
    ])
    @MainActor
    func theLineOffersOnlyWhatTheAccountCanDo(remedies: UndecryptableRemedies, line: String) {
        // Arrange
        let given = remedies

        // Act
        let help = SearchCoverageMenu.waitingHelp(given)

        // Assert
        #expect(help == line)
    }

    /// The page's Show Conversations menu carries the line of the remedies the page was given, under "Can't Be Read Yet":
    /// for an account whose security is not read yet only that the messages are searched once their keys arrive, for an
    /// unverified Mac without key storage only verifying it, and never the old line naming both remedies. Fails if the
    /// menu is built with one fixed line (the reopen of 2026-11-29: `SearchCoverageMenu.make` given back the old line
    /// left every other test passing).
    @Test @MainActor func thePagesMenuOffersTheLineOfItsRemedies() throws {
        // Arrange
        let page = try SearchPageStateTests.page()
        let room = try RoomId("!locked:example.org")
        page.model.coverage = SearchCoverageFacts(incomplete: [SearchIncompleteConversation(room: room, name: "Locked plans", limit: .waitingForKeys(messages: 4))])
        let both = "Verify this Mac or enter your recovery key to read them."

        // Act
        let unknown = page.incompleteMenu().items.map(\.title)
        page.undecryptableRemedies = UndecryptableRemedies(thisMac: .unverified, keyStorage: false)
        let verifyOnly = page.incompleteMenu().items.map(\.title)

        // Assert
        #expect(unknown.contains("They'll be searched if their keys reach this Mac."), "\(unknown)")
        #expect(verifyOnly.contains("Verify this Mac with another of your devices to read them."), "\(verifyOnly)")
        #expect(!unknown.contains(both) && !verifyOnly.contains(both), "\(unknown) \(verifyOnly)")
        #expect(unknown.firstIndex(of: "Can't Be Read Yet").map { $0 < (unknown.firstIndex(of: "Locked plans") ?? 0) } == true, "\(unknown)")
    }
}
