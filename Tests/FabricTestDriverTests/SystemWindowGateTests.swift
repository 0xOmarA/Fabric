@testable import FabricTestDriver
import Testing

/// The driver opens no System Settings pane, Control Center or menu-bar extra panel while the run asks for the
/// built-in display beside another one (`SystemWindowGate`): those windows show where their app chooses, the main
/// display, and nothing places them first. The gate is read over given environments and displays, so no test depends
/// on the Mac's displays or opens anything.
@MainActor
@Suite
struct SystemWindowGateTests {
    /// The request with the built-in display to the right of an external one refuses the session, naming what was not
    /// opened and the recorded reason; the same request with the built-in display alone, and no request beside an
    /// external display, let it open.
    @Test func sessionsAreRefusedOnlyWithTheBuiltInDisplayBesideAnother() throws {
        // Arrange
        let asked = ["FABRIC_WINDOW_SCREEN": "builtin"]
        let beside = SystemWindowGate(environment: asked) { [false, true] }
        let alone = SystemWindowGate(environment: asked) { [true] }
        let unasked = SystemWindowGate(environment: [:]) { [false, true] }

        // Act
        let refused = beside.refusal(opening: "Control Center")
        let answers = (alone.refusal(opening: "Control Center"), unasked.refusal(opening: "Control Center"))

        // Assert
        guard case .failed(let reason) = try #require(refused) else {
            Issue.record("the refusal is \(String(describing: refused))")
            return
        }
        #expect(reason.hasPrefix("skipped(windowOffTheBuiltInDisplay): Control Center was not opened"), "\(reason)")
        #expect(answers.0 == nil)
        #expect(answers.1 == nil)
    }
}
