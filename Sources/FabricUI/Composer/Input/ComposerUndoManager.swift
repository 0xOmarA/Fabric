internal import AppKit

/// Native typing may keep its undo group open until the run loop goes idle. An explicit formatting command
/// closes that typing group first, even when the window is tracking input continuously.
@MainActor
final class ComposerUndoManager: UndoManager {
    private var typingGroup: UInt64?
    private var generation: UInt64 = 0

    override init() {
        super.init()
        groupsByEvent = false
    }

    override func registerUndo(withTarget target: Any, selector: Selector, object anObject: Any?) {
        beginTypingGroupIfNeeded()
        super.registerUndo(withTarget: target, selector: selector, object: anObject)
    }

    override func __registerUndoWithTarget(_ target: Any, handler undoHandler: @escaping @MainActor (Any) -> Void) {
        beginTypingGroupIfNeeded()
        super.__registerUndoWithTarget(target, handler: undoHandler)
    }

    override func prepare(withInvocationTarget target: Any) -> Any {
        beginTypingGroupIfNeeded()
        return super.prepare(withInvocationTarget: target)
    }

    override func removeAllActions() {
        finishTypingGroup()
        super.removeAllActions()
    }

    override func undo() {
        finishTypingGroup()
        super.undo()
    }

    override func redo() {
        finishTypingGroup()
        super.redo()
    }

    func finishTypingGroup() {
        guard typingGroup != nil, groupingLevel == 1 else { return }
        typingGroup = nil
        endUndoGrouping()
    }

    private func beginTypingGroupIfNeeded() {
        guard groupingLevel == 0, !isUndoing, !isRedoing else { return }
        beginUndoGrouping()
        generation += 1
        typingGroup = generation
        RunLoop.main.perform(inModes: [.common]) { [weak self, generation] in
            MainActor.assumeIsolated {
                guard let self, self.typingGroup == generation else { return }
                self.finishTypingGroup()
            }
        }
    }
}
