public import AppKit

/// The C36 footer positions current rows against the bottom of the sidebar.
open class StatusLineStackView: NSView {
    /// The footer shows two rows before its host replaces the last with a disclosure.
    package static let maximumRows = 2
    /// Space below the last line when the footer is present.
    package static let bottomInset = HealthLineMetrics.footerBottom

    /// Row views in their displayed order.
    private var displayed: [StatusLineView] = []
    /// The height previously reported to the accessory.
    private var reportedHeight: CGFloat = 0
    /// Updates the accessory when rows arrive, disappear or change height at a new width.
    package var heightChanged: () -> Void = {}
    /// Updates other sidebar content once AppKit has placed or hidden the footer.
    package var placementChanged: () -> Void = {}

    /// Starts with a collapsed footer at the sidebar's default measure.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: HealthLineMetrics.initialWidth, height: 0))
        setAccessibilityElement(false)
    }

    /// The footer needs resolved status rows.
    public required init?(coder: NSCoder) { nil }

    /// Reading order runs down from the top of the stack.
    override public var isFlipped: Bool { true }

    /// VoiceOver reads each row as part of the sidebar.
    override public func isAccessibilityElement() -> Bool { false }

    /// Installs the current rows and tells the owning sidebar immediately.
    package func installRows(_ rows: [StatusLineView]) {
        for row in displayed where !rows.contains(where: { $0 === row }) {
            row.removeFromSuperview()
        }
        displayed = rows
        for row in rows where !subviews.contains(where: { $0 === row }) {
            addSubview(row)
        }
        setAccessibilityChildren(rows)
        invalidateIntrinsicContentSize()
        needsLayout = true
        reportedHeight = contentHeight
        heightChanged()
    }

    /// Whether the absent footer should relinquish its accessory slot.
    package var isEmpty: Bool { displayed.isEmpty }

    /// The measured height at the applied width.
    package var contentHeight: CGFloat { contentHeight(forWidth: bounds.width) }

    /// The rows and lower clearance at the proposed width, or zero when absent.
    package func contentHeight(forWidth width: CGFloat) -> CGFloat {
        isEmpty ? 0 : displayed.reduce(Self.bottomInset) { height, row in height + row.rowHeight(forWidth: width) }
    }

    /// Permits the native split to choose the width.
    override public var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: contentHeight)
    }

    /// Reports an actual size change after native layout.
    override public func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        if old != newSize {
            placementChanged()
        }
    }

    /// Reports an actual position change after native layout.
    override open func setFrameOrigin(_ newOrigin: NSPoint) {
        let old = frame.origin
        super.setFrameOrigin(newOrigin)
        if old != newOrigin {
            placementChanged()
        }
    }

    /// Reports when the footer or an ancestor is hidden.
    override open func viewDidHide() {
        super.viewDidHide()
        placementChanged()
    }

    /// Reports when the footer or an ancestor reappears.
    override public func viewDidUnhide() {
        super.viewDidUnhide()
        placementChanged()
    }

    /// Keeps the bottom inset and shares the row measure with the accessory.
    override open func layout() {
        super.layout()
        let total = contentHeight
        var y = max(bounds.height - total, 0)
        for row in displayed {
            let height = row.rowHeight(forWidth: bounds.width)
            row.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
            y += height
        }
        if abs(total - reportedHeight) > 0.5 {
            reportedHeight = total
            invalidateIntrinsicContentSize()
            heightChanged()
        }
    }
}

/// A native split accessory that gives up its height when its status footer has no rows.
package final class StatusLineAccessoryController: NSSplitViewItemAccessoryViewController {
    /// The attached kit footer.
    private let footer: StatusLineStackView
    /// The sidebar's measure before AppKit provides one.
    private let initialWidth: CGFloat
    /// The current height constraint.
    private var height: NSLayoutConstraint?
    /// Reports the applied content height so adjacent elements can follow.
    package var heightFollower: (CGFloat) -> Void = { _ in }

    /// Mounts the footer without AppKit's automatic accessory insets.
    package init(footer: StatusLineStackView, initialWidth: CGFloat) {
        self.footer = footer
        self.initialWidth = initialWidth
        super.init(nibName: nil, bundle: nil)
        automaticallyAppliesContentInsets = false
    }

    /// The native accessory is built with a footer.
    package required init?(coder: NSCoder) { nil }

    /// Uses the same height and visibility as the mounted footer.
    override package func loadView() {
        let constraint = footer.heightAnchor.constraint(equalToConstant: footer.contentHeight(forWidth: initialWidth))
        constraint.isActive = true
        height = constraint
        view = footer
        isHidden = footer.isEmpty
        footer.heightChanged = { [weak self] in self?.follow() }
    }

    /// Synchronizes the split view when the number or height of rows changes.
    private func follow() {
        let width = footer.bounds.width > 0 ? footer.bounds.width : initialWidth
        let content = footer.contentHeight(forWidth: width)
        height?.constant = content
        heightFollower(content)
        isHidden = footer.isEmpty
        footer.needsLayout = true
        parent?.view.needsLayout = true
    }
}
