package import AppKit

/// The measured pair of reachable controls for a request to join.
package final class MemberRequestActions: NSView {
    /// A native control and its measured size for the current locale.
    package struct Button {
        /// The button used by AppKit and accessibility.
        let view: NSButton
        /// The size supplied by the shared button face.
        let size: () -> CGSize

        /// Keeps the size live when the control's title changes.
        package init(_ view: NSButton, size: @escaping () -> CGSize) {
            self.view = view
            self.size = size
        }
    }

    /// The space between approval and refusal.
    private static let gap = PillActionMetrics.gap
    /// Approve is trailing; Decline sits beside it when both are offered.
    private let buttons: [Button]

    /// Mounts the native controls once, independent of which are reachable.
    package init(approve: Button, decline: Button) {
        buttons = [approve, decline]
        super.init(frame: .zero)
        for item in [decline, approve] {
            item.view.isHidden = true
            addSubview(item.view)
        }
    }

    /// Requests configure the availability of each control in code.
    package required init?(coder: NSCoder) { nil }

    /// Places the offered controls and reports where the row's identity column can end.
    package func place(trailing: CGFloat, rowHeight: CGFloat) -> CGFloat {
        let visible = buttons.filter { !$0.view.isHidden }
        guard !visible.isEmpty else { return trailing }
        var edge = trailing
        var frames: [(NSButton, CGRect)] = []
        for item in visible {
            let size = item.size()
            edge -= size.width
            frames.append((item.view, CGRect(origin: CGPoint(x: edge, y: 0), size: size)))
            edge -= Self.gap
        }
        let leading = edge + Self.gap
        let height = frames.map(\.1.height).max() ?? 0
        frame = CGRect(x: leading, y: ((rowHeight - height) / 2).rounded(), width: trailing - leading, height: height)
        for (view, rect) in frames {
            view.frame = rect.offsetBy(dx: -leading, dy: 0)
        }
        return leading - DetailsMemberRowMetrics.gutter
    }
}
