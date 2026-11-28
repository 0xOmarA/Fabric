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
}
