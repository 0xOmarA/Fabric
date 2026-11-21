import AppKit
import FabricComponents
import FabricUI
import Testing

/// Offscreen renders of the production first-run controller with no platform actions installed.
@MainActor
struct FirstRunProgressGalleryTests {
    /// Skipping verification bypasses recovery, and the progress counts only the steps available in that run.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func notificationsAfterSkippingVerificationShowStepTwoOfTwo(_ appearance: ComponentGalleryAppearance) {
        // Arrange
        let controller = firstRun(appearance)

        // Act
        let before = render(controller, appearance: appearance)
        let first = controller.page.kicker
        controller.perform(.skipStep)
        let after = render(controller, appearance: appearance)
        let headings = controller.pageView.column.subviews.compactMap { ($0 as? SetupLabel)?.stringValue }

        // Assert
        #expect(before != nil && after != nil)
        #expect(first == "Step 1 of 3")
        #expect(controller.step == .notify)
        #expect(controller.page.kicker == "Step 2 of 2")
        #expect(headings.contains("Step 2 of 2"))
    }

    /// The making, waiting and failure states keep their own message and the failure draws one muted triangle.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func recoverySetupFailureKeepsRetryAndUsesWeatherInk(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let controller = firstRun(appearance)
        controller.thisMacVerified()
        let reason = "The server could not finish setup."
        let offer = render(controller, appearance: appearance)

        // Act
        controller.perform(.makeRecoveryKey)
        let making = render(controller, appearance: appearance)
        let makingMessage = controller.page.notice?.sentence
        controller.setUpWaitsForKeys(true)
        let waiting = render(controller, appearance: appearance)
        let waitingMessage = controller.page.notice?.sentence
        controller.recoveryKeyFailed(reason)
        let failure = render(controller, appearance: appearance)

        // Assert
        #expect(offer != nil && making != nil && waiting != nil && failure != nil)
        #expect(makingMessage != nil && waitingMessage != nil && makingMessage != waitingMessage)
        #expect(controller.page.fields.isEmpty)
        #expect(!controller.page.marksInputError)
        #expect(controller.page.notice?.sentence.contains(reason) == true)
        #expect(controller.page.footer.trailing?.action == .makeRecoveryKey)
        let notices = controller.pageView.column.subviews.compactMap { $0 as? InlineNoticeView }
        let notice = try #require(notices.first)
        let glyph = notice.glyph
        #expect(notices.count == 1)
        #expect(glyph.frame.size == CGSize(width: 12, height: 10))
        #expect(glyph.contentTintColor == FabricColor.color(.metaText))
    }

    /// Opens the verification step for an account that can also set up recovery.
    private func firstRun(_ appearance: ComponentGalleryAppearance) -> FirstRunController {
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: false)
        let controller = FirstRunController(plan: plan, appIcon: nil, options: .fixed(DisplayOptions(motion: .reduced)))
        controller.pageView.contrast = appearance.increasedContrast ? .increased : .standard
        return controller
    }

    /// Captures the controller's page without making any window, field editor or security request.
    private func render(_ controller: FirstRunController, appearance: ComponentGalleryAppearance) -> NSBitmapImageRep? {
        ComponentGallery.bitmap(size: CGSize(width: 760, height: 480), appearance: appearance) { _ in controller.pageView }
    }
}
