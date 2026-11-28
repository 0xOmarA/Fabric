import AppKit
import FabricUI
import Testing

/// An assistive press on a details row is answered before the row's command is sent, on the next turn of the main
/// queue: a command that opens a sheet whose field takes the keyboard (Report conversation…'s reason) inside the press
/// made AppKit answer the client AXError -25205, VoiceOver's "failed", in some runs although the sheet opened (B12).
@MainActor
struct DetailsRowPressTests {
    /// Report conversation…'s row answers the press, has sent nothing yet, and sends its command once on the next turn.
    @Test func aPressIsAnsweredBeforeTheRowsCommandIsSent() async {
        // Arrange
        let shown = DetailsControlsClickTests.shown(.action(title: "Report conversation…", symbol: nil, isDestructive: false, command: .reportConversation))

        // Act
        let answer = shown.row.accessibilityPerformPress()
        let duringThePress = shown.sent()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        let afterATurn = shown.sent()

        // Assert
        #expect(answer)
        #expect(duringThePress.isEmpty)
        #expect(afterATurn == [.reportConversation])
    }
}
