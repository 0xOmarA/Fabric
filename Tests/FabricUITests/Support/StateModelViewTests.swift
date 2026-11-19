import AppKit
import FabricPresentation
import SwiftUI
import Testing

/// A form model whose state is a line of text.
@MainActor
private final class Line: StateModel<String> {
    /// Moves to `text`.
    func show(_ text: String) {
        move(to: text)
    }
}

/// The states a view's body read, in order.
@MainActor
private final class Reads {
    /// Every state the body read.
    var seen: [String] = []
}

/// A view that shows the model's state and records each state its body reads.
private struct LineView: View {
    /// The model shown.
    let model: Line
    /// Where each read is recorded.
    let reads: Reads

    var body: some View {
        let state = model.state
        reads.seen.append(state)
        return Text(state)
    }
}

/// `StateModel` lives in FabricPresentation, which has no SwiftUI, and tracks `state` through the Observation registrar
/// alone (backbone G11): a SwiftUI view that reads the state in its body is drawn again when the model moves, as the
/// window's forms are.
@MainActor
struct StateModelViewTests {
    /// A move of the model reaches the hosted view that read the state, which draws the new state.
    @Test func aMovedStateRedrawsTheViewThatReadsIt() async {
        // Arrange
        let model = Line("before")
        let reads = Reads()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: LineView(model: model, reads: reads))
        defer { window.close() }
        let first = await Self.untilRead("before", by: reads, in: window)

        // Act
        model.show("after")
        let second = await Self.untilRead("after", by: reads, in: window)

        // Assert
        #expect(first, "the body read \(reads.seen)")
        #expect(second, "the body read \(reads.seen) after the move")
        #expect(reads.seen.last == "after")
    }

    /// Whether the body read `state`, laying the window out and yielding to the main queue between looks, at most 200
    /// times: SwiftUI draws a change on a later turn of the main queue.
    private static func untilRead(_ state: String, by reads: Reads, in window: NSWindow) async -> Bool {
        for _ in 0..<200 {
            if reads.seen.last == state {
                return true
            }
            window.contentView?.layoutSubtreeIfNeeded()
            await withCheckedContinuation { (resumed: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { resumed.resume() }
            }
        }
        return false
    }
}
