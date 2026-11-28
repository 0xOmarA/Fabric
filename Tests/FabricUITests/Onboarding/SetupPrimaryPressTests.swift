import AppKit
import Testing

@testable import FabricUI

/// An assistive press on a sign-in page's primary (Continue) is answered before it clicks, on the next turn of the main
/// queue: Continue moves to a page whose field takes the keyboard, and doing that inside the press made AppKit answer
/// the client AXError -25205, VoiceOver's "failed", in some runs although the page moved on (A5).
@MainActor
struct SetupPrimaryPressTests {
    /// Counts the clicks it receives.
    final class Counter: NSObject {
        /// The clicks received.
        var count = 0

        /// The primary's action.
        @objc func act(_ sender: Any?) {
            count += 1
        }
    }

    /// Continue answers the press, has not clicked yet, and clicks once on the next turn; a disabled Continue takes no
    /// press.
    @Test func aPressIsAnsweredBeforeContinueClicks() async {
        // Arrange
        let counter = Counter()
        let enabled = SetupPrimaryButton(title: "Continue", contrast: .standard)
        let disabled = SetupPrimaryButton(title: "Continue", contrast: .standard)
        for button in [enabled, disabled] {
            button.target = counter
            button.action = #selector(Counter.act(_:))
        }
        disabled.isEnabled = false

        // Act
        let answers = [enabled.accessibilityPerformPress(), disabled.accessibilityPerformPress()]
        let duringThePress = counter.count
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        let afterATurn = counter.count

        // Assert
        #expect(answers == [true, false])
        #expect(duringThePress == 0)
        #expect(afterATurn == 1)
    }
}
