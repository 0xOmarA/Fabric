import AppKit
import FabricComponents
import FabricJSON
import FabricUI
import Testing

/// Send pressed through Accessibility, as VoiceOver and the real-window rows press it (row B30, 2026-11-19: the press
/// sent the message and AppKit answered -25205, because the send turned Send off within the press). The press answers
/// that it acted whenever Send could send when it was asked, and a Send that cannot send answers no and does nothing.
@MainActor
@Suite
struct ComposerSendPressTests {
    /// Counts the button's action and turns the button off in it, as the send that empties the box does.
    @MainActor
    final class TurnsOff: NSObject {
        /// The button.
        weak var button: ComposerSendButton?
        /// How many times the action ran.
        var presses = 0

        /// The action.
        @objc func pressed(_ sender: Any?) {
            presses += 1
            button?.isTinted = false
        }
    }

    /// A Send that can send answers a press that turns it off in its own action: it acted, once. The action runs after
    /// the press is answered, so the element the assistive client reads again still says enabled (row B30: the send
    /// emptied the box inside the press and VoiceOver was answered AXError -25205 although the message went out).
    @Test func aPressThatTurnsSendOffAnswersThatItActed() async {
        // Arrange
        let button = ComposerSendButton()
        let target = TurnsOff()
        target.button = button
        button.target = target
        button.action = #selector(TurnsOff.pressed(_:))
        button.isTinted = true

        // Act
        let answered = button.accessibilityPerformPress()
        let duringAnswer = (presses: target.presses, enabled: button.isAccessibilityEnabled())
        await Task.yield()

        // Assert
        #expect(answered)
        #expect(duringAnswer.presses == 0 && duringAnswer.enabled)
        #expect(target.presses == 1)
        #expect(!button.isAccessibilityEnabled())
    }

    /// A Send that cannot send answers no and runs nothing.
    @Test func aSendThatCannotSendRefusesThePress() {
        // Arrange
        let button = ComposerSendButton()
        let target = TurnsOff()
        button.target = target
        button.action = #selector(TurnsOff.pressed(_:))

        // Act
        let answered = button.accessibilityPerformPress()

        // Assert
        #expect(!answered)
        #expect(target.presses == 0)
    }

    /// In the bound box, with text typed and with text set as the field's accessibility value (as a row's driver and
    /// VoiceOver set it), Send's accessibility press sends that text and answers that it acted.
    @Test(arguments: [false, true])
    func theBoxsSendAnswersAPress(setAsValue: Bool) async {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let view = fixture.controller.textView
        if setAsValue {
            view.setAccessibilityValue("set from outside")
        } else {
            fixture.type("set from outside")
        }
        let couldSend = surface.sendButton.isAccessibilityEnabled()

        // Act
        let answered = surface.sendButton.accessibilityPerformPress()
        await Task.yield()
        await fixture.controller.sendsSettled()

        // Assert
        #expect(couldSend)
        #expect(answered)
        #expect(ComposerSendQueueTests.bodies(fixture) == ["set from outside"])
        #expect(view.string.isEmpty)
    }
}
