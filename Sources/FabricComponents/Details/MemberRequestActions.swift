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
        guard let placed = fit(trailing: trailing, rowHeight: rowHeight) else { return trailing }
        if frame != placed {
            frame = placed
        }
        return placed.minX - DetailsMemberRowMetrics.gutter
    }

    /// Places the offered controls inside this view and returns the frame the pair needs in the row, ending at
    /// `trailing`, without moving this view: a caller that hosts it elsewhere seats it once. Nil when none is offered.
    /// Every frame is assigned only when it changes, so a layout pass that places the pair leaves the window settled.
    package func fit(trailing: CGFloat, rowHeight: CGFloat) -> CGRect? {
        let visible = buttons.filter { !$0.view.isHidden }
        guard !visible.isEmpty else { return nil }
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
        for (view, rect) in frames {
            let local = rect.offsetBy(dx: -leading, dy: 0)
            if view.frame != local {
                view.frame = local
            }
        }
        return CGRect(x: leading, y: ((rowHeight - height) / 2).rounded(), width: trailing - leading, height: height)
    }
}
