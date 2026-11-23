public import AppKit

/// The headings and coverage notices in the Members tab's results.
open class DetailsListLabel: NSView {
    /// The measured distance from the top of each kind of row.
    nonisolated package enum Placement: Sendable, Equatable {
        /// A partial list or filtered list notice.
        case notice
        /// A heading with the count of its group.
        case heading

        /// Keeps the text on its inset baseline.
        var top: CGFloat { self == .heading ? 8 : 2 }
    }

    /// The native label, with the host's wording and font.
    private let label: NSTextField
    /// Its vertical placement on the table row.
    private let placement: Placement
    /// The sheet's common side inset.
    private let inset: CGFloat

    /// Installs the measured label for the table to place.
    package init(label: NSTextField, placement: Placement, inset: CGFloat) {
        self.label = label
        self.placement = placement
        self.inset = inset
        super.init(frame: .zero)
        addSubview(label)
    }

    /// Rows are constructed by their section.
    public required init?(coder: NSCoder) { nil }

    /// Each baseline is measured from the top of its row.
    override public var isFlipped: Bool { true }

    /// Keeps the notice and group heading aligned to the Members column.
    override public func layout() {
        super.layout()
        label.sizeToFit()
        label.frame = CGRect(x: inset, y: placement.top, width: max(bounds.width - 2 * inset, 0), height: label.frame.height)
    }
}
