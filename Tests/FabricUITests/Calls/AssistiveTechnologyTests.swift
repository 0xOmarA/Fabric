import FabricUI
import Testing

/// Which assistive technologies hold the large call window's controls (DESIGN.md 3.25.4): each of VoiceOver, Full
/// Keyboard Access and Switch Control alone does, since each reaches the controls without moving the pointer; none of
/// them running does not.
@Suite struct AssistiveTechnologyTests {
    /// One case: the flags and whether the controls stay.
    struct Case: Sendable, CustomTestStringConvertible {
        /// The flags.
        let running: AssistiveTechnology
        /// Whether the controls stay.
        let holds: Bool
        /// The flags set, by name.
        var testDescription: String {
            [running.voiceOver ? "VoiceOver" : nil, running.fullKeyboardAccess ? "Full Keyboard Access" : nil,
             running.switchControl ? "Switch Control" : nil].compactMap(\.self).joined(separator: ", ").ifEmpty("none")
        }
    }

    /// Any enabled assistive technology in the list keeps the call controls visible.

    @Test(arguments: [
        Case(running: AssistiveTechnology(voiceOver: true, fullKeyboardAccess: false, switchControl: false), holds: true),
        Case(running: AssistiveTechnology(voiceOver: false, fullKeyboardAccess: true, switchControl: false), holds: true),
        Case(running: AssistiveTechnology(voiceOver: false, fullKeyboardAccess: false, switchControl: true), holds: true),
        Case(running: AssistiveTechnology(voiceOver: false, fullKeyboardAccess: false, switchControl: false), holds: false),
    ])
    func eachTechnologyThatSkipsThePointerHoldsTheControls(_ example: Case) {
        // Arrange
        let running = example.running

        // Act
        let holds = running.holdsControls

        // Assert
        #expect(holds == example.holds)
    }
}

extension String {
    /// The string, or `fallback` when it is empty.
    fileprivate func ifEmpty(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }
}
