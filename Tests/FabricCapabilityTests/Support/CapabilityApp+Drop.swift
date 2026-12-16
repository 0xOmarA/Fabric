import AppKit
import FabricAppRole
import FabricTestViews
import FabricUI

/// Dropping files on the shown conversation as a drag from Finder does: the drag enters the place it is dropped on,
/// then drops there, each step run as an AppKit event runs (`act(_:)`).
extension CapabilityApp {
    /// Where a drag is dropped.
    enum DropPlace {
        /// The conversation card, over the transcript.
        case conversation
        /// The message box's text.
        case messageBox
    }

    /// Drags `drag` over `place` of the shown room and drops it; returns whether the drop was taken.
    func drop(_ drag: ScriptedDrag, on place: DropPlace) async throws -> Bool {
        let pane = try window.pane
        let target: NSView
        switch place {
        case .conversation:
            target = pane.body
        case .messageBox:
            guard let composer = pane.composer else {
                throw CapabilityFailure.noComposer
            }
            target = composer.textView
        }
        let taken = DropAnswer()
        await act {
            _ = target.draggingEntered(drag)
            taken.value = target.prepareForDragOperation(drag) && target.performDragOperation(drag)
        }
        return taken.value
    }
}

/// Whether a drop was taken.
@MainActor
final class DropAnswer {
    /// The answer.
    var value = false
}
