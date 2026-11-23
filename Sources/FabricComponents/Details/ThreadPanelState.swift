package import AppKit

/// The C54 thread card's waiting or inline failure content beneath its header.
package final class ThreadPanelState: NSView {
    /// Keeps feedback inside the transcript's leading and trailing margins.
    private let inset: CGFloat
    /// The body supplied by the existing loading and inline failure components.
    private var feedback: NSView?
    /// How deeply the feedback view draws at its available width.
    private var height: (CGFloat) -> CGFloat = { _ in 0 }

    /// Starts with a clear field for the first 150 ms of a read.
    package init(inset: CGFloat) {
        self.inset = inset
        super.init(frame: .zero)
    }

    /// The host installs its feedback in code.
    package required init?(coder: NSCoder) { nil }

    /// Positions feedback below the header, in reading order.
    override package var isFlipped: Bool { true }

    /// Replaces the current feedback, measuring the new view to the available width.
    package func show(_ view: NSView?, height: @escaping (CGFloat) -> CGFloat = { _ in 0 }) {
        feedback?.removeFromSuperview()
        feedback = view
        self.height = height
        if let view {
            addSubview(view)
        }
        needsLayout = true
    }

    /// Places and clips one loading or failure state inside the card's viewport.
    override package func layout() {
        super.layout()
        guard let feedback else { return }
        let width = max(0, bounds.width - 2 * inset)
        feedback.frame = CGRect(x: inset, y: inset, width: width, height: min(height(width), max(0, bounds.height - inset)))
    }
}
