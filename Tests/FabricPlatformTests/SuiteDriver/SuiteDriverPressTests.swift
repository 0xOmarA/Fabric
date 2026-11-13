import AppKit
import FabricPlatform
import Testing

/// The in-app driver refuses to press an element that is not enabled, with the status and words the outside driver
/// (`axdrive`) uses: AppKit answers a press on a disabled control as it answers one that acted and then does nothing, so
/// a row would read a press that never acted as done (2026-11-13: the shared sign-in step pressed a disabled Back).
@MainActor
struct SuiteDriverPressTests {
    /// A disabled button is refused with status 6, naming its title and the query that matched it; an enabled
    /// one is not refused.
    @Test func aDisabledButtonIsRefusedAndAnEnabledOneIsNot() throws {
        // Arrange
        let disabled = NSButton(title: "Back", target: nil, action: nil)
        disabled.isEnabled = false
        let enabled = NSButton(title: "Not Now", target: nil, action: nil)
        let disabledElement = try #require(AccessibilityElement(disabled))
        let enabledElement = try #require(AccessibilityElement(enabled))

        // Act
        let refused = SuiteDriverCommands.pressRefusal(of: disabledElement, query: "role=AXButton;exact=Back")
        let allowed = SuiteDriverCommands.pressRefusal(of: enabledElement, query: "role=AXButton;exact=Not Now")

        // Assert
        #expect(refused?.status == 6)
        // A button in no window reports no role of its own (AXUnknown); its title, the query and the reason are what count.
        #expect(refused?.err.hasPrefix("press refused: the ") == true)
        #expect(refused?.err.hasSuffix(" “Back” that role=AXButton;exact=Back matches is not enabled\n") == true)
        #expect(allowed == nil)
    }
}
