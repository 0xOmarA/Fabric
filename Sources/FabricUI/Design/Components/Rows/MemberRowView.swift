internal import AppKit
internal import FabricComponents
internal import FabricCore

/// A member row in the read-only member window or the Details roster.
/// The read-only row speaks its two labels together. Details supplies the profile and menu controls as a cell.
final class MemberRowView: NSTableRowView {
    /// The two layouts used by the shipped member lists.
    enum Variant {
        /// A name and membership caption in the read-only list.
        case summary
        /// A selectable row in the Details roster, with the roster's cell as its content.
        case details

        /// AppKit reuses a view only inside its variant.
        var reuseIdentifier: NSUserInterfaceItemIdentifier {
            switch self {
            case .summary: NSUserInterfaceItemIdentifier("members.row")
            case .details: NSUserInterfaceItemIdentifier("details.members.row")
            }
        }
    }

    /// The read-only member window's input.
    struct Summary: Equatable {
        /// The member's stable identity across filtering and refreshes.
        let id: UserId
        /// The visible name.
        let name: String
        /// A short membership caption, when applicable.
        let detail: String
    }

    /// The row's fixed layout and interaction policy.
    private let variant: Variant
    /// The read-only labels, absent on a Details row.
    private let text: RowTextView?
    /// The member shown in the read-only variant.
    private var summary: Summary?
    /// The one VoiceOver target for the read-only text.
    let summaryTarget: RowPressTarget?
    /// Contrast injected by the offscreen gallery. A live view also reads native display appearance.
    var contrast = ContrastSetting.standard {
        didSet { needsDisplay = true }
    }
    /// The pointer is over the Details row.
    var isHovered = false {
        didSet {
            guard isHovered != oldValue else {
                return
            }
            needsDisplay = true
            memberCell?.isHovered = isHovered || isPressed
            actionCell?.isLit = isHovered || isPressed
        }
    }

    /// The table owns the active member press. Its plate has precedence over hover.
    var isPressed = false {
        didSet {
            guard isPressed != oldValue else { return }
            needsDisplay = true
            memberCell?.isHovered = isHovered || isPressed
            actionCell?.isLit = isHovered || isPressed
        }
    }

    /// An empty row of the given table's variant.
    init(_ variant: Variant) {
        self.variant = variant
        text = variant == .summary ? RowTextView() : nil
        summaryTarget = variant == .summary ? RowPressTarget() : nil
        super.init(frame: .zero)
        identifier = variant.reuseIdentifier
        if let text, let summaryTarget {
            addSubview(text)
            summaryTarget.install(in: self)
            summaryTarget.role = .staticText
            summaryTarget.read = { [weak self] in self?.spokenSummary }
        }
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The passive labels use top-down coordinates. Details keeps the table's own coordinate system.
    override var isFlipped: Bool {
        variant == .summary || super.isFlipped
    }

    /// Updates the read-only text together when a member changes or the row binds a new member.
    func show(_ summary: Summary) {
        guard variant == .summary, summary != self.summary else {
            return
        }
        self.summary = summary
        needsLayout = true
    }

    /// The spoken name and membership caption, in visual order.
    private var spokenSummary: String? {
        guard let summary else {
            return nil
        }
        return summary.detail.isEmpty ? summary.name : "\(summary.name), \(summary.detail)"
    }

    /// The current Details cell when this row holds Add People.
    private var actionCell: DetailsMemberActionRow? {
        guard variant == .details, numberOfColumns > 0 else {
            return nil
        }
        return view(atColumn: 0) as? DetailsMemberActionRow
    }

    /// The current Details cell when this row contains a member.
    private var memberCell: DetailsMemberCell? {
        guard variant == .details, numberOfColumns > 0 else {
            return nil
        }
        return view(atColumn: 0) as? DetailsMemberCell
    }

    /// Whether the Details keyboard cursor is on this row.
    private var isFocused: Bool {
        isSelected && listFocused
    }

    /// Redraws and updates any Details action when selection moves.
    override var isSelected: Bool {
        didSet { focusChanged() }
    }

    /// Redraws and updates any Details action when the table gains or loses focus.
    var listFocused = false {
        didSet { if listFocused != oldValue, isSelected { focusChanged() } }
    }

    /// Applies the same focus state to the row fill and the cell's menu button.
    private func focusChanged() {
        needsDisplay = true
        memberCell?.isFocused = isFocused
    }

    /// Draws the native summary background, or the Details plate on hover or active keyboard selection.
    override func drawBackground(in dirtyRect: NSRect) {
        guard variant == .details else {
            super.drawBackground(in: dirtyRect)
            return
        }
        guard isPressed || isHovered || isFocused else {
            return
        }
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        FabricColor.resolved(isPressed ? .rowPressed : .detailsRowHover, in: appearance).color.setFill()
        bounds.fill()
        if isFocused {
            FabricColor.resolved(.link, in: appearance).color.setStroke()
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 2), xRadius: 6, yRadius: 6)
            ring.lineWidth = 2
            ring.stroke()
        }
    }

    /// The summary table keeps AppKit selection. The Details roster expresses selection through its focus plate.
    override func drawSelection(in dirtyRect: NSRect) {
        if variant == .summary {
            super.drawSelection(in: dirtyRect)
        }
    }

    /// Places the passive name and the trailing membership caption in their measured columns.
    override func layout() {
        super.layout()
        guard let text else {
            return
        }
        text.frame = bounds
        guard let summary else {
            text.show([])
            return
        }
        let columns = MemberRowLayout.summary(in: bounds, inset: 12, gap: 4)
        text.show([
            RowLine(text: summary.name, frame: columns.name, style: .summary),
            RowLine(text: summary.detail, frame: columns.caption, style: .secondary, alignment: .trailing),
        ])
    }

    /// The visible summary text geometry, read by the member gallery.
    var summaryLines: [RowLine] {
        text?.shownLines ?? []
    }

    /// Drops reused member text and hover state.
    override func prepareForReuse() {
        super.prepareForReuse()
        summary = nil
        isHovered = false
        isPressed = false
        needsLayout = true
    }
}
