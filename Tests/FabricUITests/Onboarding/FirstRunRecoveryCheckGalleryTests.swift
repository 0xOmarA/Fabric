import AppKit
import FabricComponents
@testable import FabricUI
import Testing

/// The check keeps the recovery form visible and holds its Back action until the prepared answer arrives.
@MainActor
struct FirstRunRecoveryCheckGalleryTests {
    /// A waiting result holds Back, and a refusal returns the existing field and native action.
    @Test(arguments: ComponentGalleryAppearance.allCases, [760, 1280])
    func checkingRecoveryHoldsBackUntilTheResult(_ appearance: ComponentGalleryAppearance, width: Int) throws {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: true)
        let options = DisplayOptions(contrast: appearance.increasedContrast ? .increased : .standard, motion: .reduced)
        let controller = FirstRunController(plan: plan, appIcon: nil, options: .fixed(options))
        controller.perform(.verifyWithRecoveryKey)
        let view = controller.pageView
        let rest = try #require(view.leadingButton)
        let enabledBefore = rest.isEnabled
        let size = CGSize(width: width, height: width == 760 ? 490 : 800)
        let box = try #require(view.box(of: .recoveryKey))
        let field = try #require(view.field(.recoveryKey))
        let primary = try #require(view.trailingButton)

        // Act
        view.onEdit(.recoveryKey, "fixture-only")
        let ready = ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view }
        let readyFrames = [box.frame, primary.frame, rest.frame]
        let readySpinners = Self.spinners(in: view)
        controller.perform(.submitRecoveryKey)
        let waiting = ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view }
        let waitingFrames = [box.frame, primary.frame, rest.frame]
        let waitingSpinners = Self.spinners(in: view)
        let waitingSpinnerIsInPrimary = waitingSpinners.first?.isDescendant(of: primary) == true
        let statusVisible = view.rows.flatMap(\.views).contains { ($0 as? NSTextField)?.stringValue == view.page.notice?.sentence }
        let enabledWhileWaiting = view.leadingButton?.isEnabled
        let checkIsRunning = view.page.footer.trailing?.isRunning
        controller.recoveryRefused("That key could not verify this Mac.")
        let refused = ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view }
        let refusedFrames = [box.frame, primary.frame, rest.frame]
        let suffix = "\(width)-\(appearance)"
        if let ready { try SetupGalleryImage.write(ready, named: "recovery-ready-\(suffix)") }
        if let waiting { try SetupGalleryImage.write(waiting, named: "recovery-checking-\(suffix)") }
        if let refused { try SetupGalleryImage.write(refused, named: "recovery-refused-\(suffix)") }

        // Assert
        #expect(ready != nil && waiting != nil && refused != nil)
        #expect(readyFrames == waitingFrames)
        #expect(waitingFrames == refusedFrames)
        #expect(view.field(.recoveryKey) === field && view.trailingButton === primary)
        #expect(statusVisible)
        #expect(readySpinners.isEmpty && Self.spinners(in: view).isEmpty)
        #expect(waitingSpinners.count == 1 && waitingSpinnerIsInPrimary)
        #expect(enabledBefore && enabledWhileWaiting == false)
        #expect(checkIsRunning == true)
        #expect(view.leadingButton === rest && rest.isEnabled)
        #expect(view.page.notice == .refusal("That key could not verify this Mac."))
    }

    /// The mounted progress indicators, including one inside the primary.
    private static func spinners(in view: NSView) -> [SetupSpinner] {
        view.subviews.flatMap { child in
            if let spinner = child as? SetupSpinner { return [spinner] }
            return spinners(in: child)
        }
    }
}
