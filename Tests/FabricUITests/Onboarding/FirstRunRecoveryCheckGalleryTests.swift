import AppKit
import FabricComponents
@testable import FabricUI
import Testing

/// The check keeps the recovery form visible and holds its Back action until the prepared answer arrives.
@MainActor
struct FirstRunRecoveryCheckGalleryTests {
    /// A waiting result holds Back, and a refusal returns the existing field and native action.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func checkingRecoveryHoldsBackUntilTheResult(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: true)
        let options = DisplayOptions(contrast: appearance.increasedContrast ? .increased : .standard, motion: .reduced)
        let controller = FirstRunController(plan: plan, appIcon: nil, options: .fixed(options))
        controller.perform(.verifyWithRecoveryKey)
        let view = controller.pageView
        let rest = try #require(view.leadingButton)
        let enabledBefore = rest.isEnabled
        let size = CGSize(width: 760, height: 490)

        // Act
        view.onEdit(.recoveryKey, "fixture-only")
        controller.perform(.submitRecoveryKey)
        let waiting = ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view }
        let enabledWhileWaiting = view.leadingButton?.isEnabled
        let checkIsRunning = view.page.footer.trailing?.isRunning
        controller.recoveryRefused("That key could not verify this Mac.")
        let refused = ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view }

        // Assert
        #expect(waiting != nil && refused != nil)
        #expect(enabledBefore && enabledWhileWaiting == false)
        #expect(checkIsRunning == true)
        #expect(view.leadingButton === rest && rest.isEnabled)
        #expect(view.page.notice == .refusal("That key could not verify this Mac."))
    }
}
