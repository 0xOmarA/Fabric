@testable import FabricTestDriver
import FabricTestChannel
import Testing

/// The driver opens no System Settings pane, Control Center or menu-bar extra panel while the run asks for the
/// built-in display (`SystemWindowGate`), with one display or more: opening any of them takes the person's focus, and
/// beside another display they also show where their app chooses, the main display. The gate is read over given
/// environments and displays, so no test depends on the Mac's displays or opens anything.
@MainActor
@Suite
struct SystemWindowGateTests {
    /// The request with the built-in display to the right of an external one refuses the session, naming what was not
    /// opened and the window's reason, and so does the request with the lid closed and an external display alone; the
    /// same request with the built-in display alone refuses it too, naming the person's focus; no request beside an
    /// external display lets it open.
    @Test func sessionsAreRefusedWheneverTheRunAsksForTheBuiltInDisplay() throws {
        // Arrange
        let asked = ["FABRIC_WINDOW_SCREEN": "builtin"]
        let beside = SystemWindowGate(environment: asked) { [false, true] }
        let lidClosed = SystemWindowGate(environment: asked) { [false] }
        let alone = SystemWindowGate(environment: asked) { [true] }
        let unasked = SystemWindowGate(environment: [:]) { [false, true] }

        // Act
        let refusals = (beside.refusal(opening: "Control Center"), alone.refusal(opening: "System Settings (Login Items)"))
        let lidClosedAnswer = lidClosed.refusal(opening: "Control Center")
        let unaskedAnswer = unasked.refusal(opening: "Control Center")

        // Assert
        guard case .failed(let besideReason) = try #require(refusals.0), case .failed(let aloneReason) = try #require(refusals.1),
            case .failed(let lidClosedReason) = try #require(lidClosedAnswer)
        else {
            Issue.record("the refusals are \(String(describing: refusals)), \(String(describing: lidClosedAnswer))")
            return
        }
        #expect(besideReason.hasPrefix("skipped(windowOffTheBuiltInDisplay): Control Center was not opened"), "\(besideReason)")
        #expect(lidClosedReason.hasPrefix("skipped(windowOffTheBuiltInDisplay): Control Center was not opened"), "\(lidClosedReason)")
        #expect(aloneReason.hasPrefix("skipped(takesFocus): System Settings (Login Items) was not opened"), "\(aloneReason)")
        #expect(unaskedAnswer == nil)
    }
}
