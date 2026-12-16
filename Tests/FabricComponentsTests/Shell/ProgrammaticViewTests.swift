import AppKit
import FabricComponents
import Testing

/// Native decoding can still reach an initializer that is unavailable to Swift callers.
@MainActor
struct ProgrammaticViewTests {
    /// With a failable designated initializer in the superclass, Swift tries to destroy the
    /// uninitialized existential in each subclass when decoding fails, crashing instead of returning nil.
    @Test func decodingFailsBeforeTouchingSubclassStorage() {
        // Arrange
        let view: NSView.Type = type(of: Content(content: "label"))
        let controller: NSViewController.Type = type(of: Controller(content: "account"))
        let coder = NSCoder()

        // Act
        let decodedView = view.init(coder: coder)
        let decodedController = controller.init(coder: coder)

        // Assert
        #expect(decodedView == nil)
        #expect(decodedController == nil)
    }

    private final class Content: FlippedProgrammaticView {
        let content: any Equatable

        init(content: any Equatable) {
            self.content = content
            super.init(frame: .zero)
        }
    }

    private final class Controller: ProgrammaticViewController {
        let content: any Equatable

        init(content: any Equatable) {
            self.content = content
            super.init()
        }
    }
}
