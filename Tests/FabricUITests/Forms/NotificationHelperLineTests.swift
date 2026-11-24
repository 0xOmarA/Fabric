import FabricRuntime
import Testing

@testable import FabricUI

/// Settings › Notifications' background helper (DESIGN 3.24.7): a problem it can repair is said once, beside its fix
/// (C-75).
@MainActor
struct NotificationHelperLineTests {
    /// A helper problem the line under the checkbox offers a fix for is said there, not again in the checkbox's help; one
    /// with no fix stays in the help, where it is the only place it is said.
    @Test func aHelperProblemIsSaidOnce() {
        // Arrange
        let fixable = AgentStatusLine.unavailable(.loginItemNeedsApproval)
        let unfixable = AgentStatusLine.unavailable(.agentOutdated)

        // Act
        let fixableHelp = NotificationSettingsView.backgroundHelp(fixable)
        let unfixableHelp = NotificationSettingsView.backgroundHelp(unfixable)

        // Assert
        #expect(!fixableHelp.contains(BannerCopy.delivery(.loginItemNeedsApproval)), "\(fixableHelp)")
        #expect(NotificationSettingsView.repair(of: fixable)?.fix == .openLoginItems)
        #expect(unfixableHelp.contains(BannerCopy.delivery(.agentOutdated)), "\(unfixableHelp)")
        #expect(NotificationSettingsView.repair(of: unfixable) == nil)
    }
}
