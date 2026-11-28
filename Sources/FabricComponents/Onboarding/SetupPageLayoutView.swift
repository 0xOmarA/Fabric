public import AppKit

/// How a page's column is laid out (3.22.1, 3.23).
nonisolated package enum SetupPageArrangement: Sendable, Equatable {
    /// Slack's sign-in page (`states/001`, `states/002`): the header, the title and the parts centred in a 400 pt column,
    /// the primary under the fields and the leading button centred at the column's foot.
    case centred
    /// Slack's onboarding step (`states/012`, gallery `02-desktop-onboarding/04` and `05`, `06-guided-tutorial/01`): no
    /// header; the kicker, the title and the lead at the column's leading edge; the buttons on one row at the leading
    /// edge, the primary first and the leading button ("Skip this step") last.
    case step
    /// A sheet of an operation in Settings (V1N-2), as every other Settings sheet: no header; the title, body and parts
    /// at the leading edge `SetupPageMetrics.sheetInset` in; the buttons on one row at the trailing edge, Cancel before
    /// the primary.
    case sheet
}

/// The kinds of row the column stacks, which decide the gaps between them (DESIGN 3.22.2).
nonisolated package enum SetupRowKind: Equatable, Sendable {
    /// The header.
    case header
    /// The first-run kicker.
    case kicker
    /// The title.
    case title
    /// The body.
    case body
    /// A text field.
    case field
    /// The region pop-up.
    case popUp
    /// A link right-aligned under the part above.
    case trailingLink
    /// A link centred under the body.
    case centredLink
    /// The "or" divider.
    case divider
    /// A method button.
    case method
    /// Create Account… with its lead-in.
    case createAccount
    /// The uncommon ways in.
    case other
    /// A 13 pt `metaText` line.
    case line
    /// The notice slot: a status line.
    case notice
    /// A field's error or weather line, Slack's field error line (`states/030`).
    case fieldLine
    /// The callout, Slack's yellow note, with its pointer up at the field.
    case callout
    /// The device grant's QR code.
    case qrCode
    /// The device grant's code.
    case grantCode
    /// The setting-up spinner.
    case spinner
    /// A terms row or a checkbox.
    case checkbox
    /// The recovery key.
    case recoveryKey
    /// The primary under the fields.
    case primary
    /// The leading button at the column's foot.
    case leading
    /// An onboarding step's buttons on one row: the primary, the methods and the leading button.
    case buttons

    /// Whether a row of this kind is the page's input, which the primary follows with the links, lines and notices
    /// under it: fields, the pop-up and the checkboxes.
    package var isInput: Bool {
        switch self {
        case .field, .popUp, .checkbox: true
        default: false
        }
    }

    /// Whether a row of this kind starts what comes after the primary: the "OR" divider, the provider buttons, Create
    /// Account… and the uncommon ways in.
    package var followsPrimary: Bool {
        switch self {
        case .divider, .method, .createAccount, .other: true
        default: false
        }
    }
}

/// One row of the column: its views, its height, the gap above it and how it places its views in a frame the column's
/// width.
package struct SetupRow {
    /// What the row is.
    package let kind: SetupRowKind
    /// The gap above the row.
    package var gap: CGFloat = 0
    /// The row's height.
    package fileprivate(set) var height: CGFloat
    /// The row's views.
    package let views: [NSView]
    /// Frames the views in the row's frame.
    package let place: (CGRect) -> Void

    /// A measured row and the placement of its children within the column.
    package init(kind: SetupRowKind, height: CGFloat, views: [NSView], place: @escaping (CGRect) -> Void) {
        self.kind = kind
        self.height = height
        self.views = views
        self.place = place
    }

    /// Keeps the measured slot in the column while its content appears, clears or grows.
    package func reservingSpace(for content: SetupRow?) -> SetupRow {
        SetupRow(kind: kind, height: max(height, content?.height ?? 0), views: content?.views ?? []) { frame in
            content?.place(frame)
        }
    }
}


/// The sign-in or onboarding page's fitted column, with an overlay scroller only when its rows overflow.
open class SetupPageLayoutView: NSView {
    /// Whether the column is centred for sign-in or leading-aligned for an onboarding step.
    package var arrangement: SetupPageArrangement
    /// The placed rows, in reading order.
    package private(set) var rows: [SetupRow] = []
    /// The QR row when this page shows the device grant and its manual entry code.
    private var deviceGrantIndex: Int?
    /// The top-down container for the page's rows.
    package let contentColumn = SetupColumnView()
    /// Keeps the registration actions visible when the entry form must scroll.
    package var keepsFooterInView = false
    /// Host-supplied copy for the scroll hint on a device sign-in that overflows.
    package var deviceGrantScrollHint: NSAttributedString?
    /// Holds only the pinned actions. It does not cover the scrollable fields.
    private let footer = SetupColumnView()
    /// The quiet continuation line above the reserved footer or viewport margin.
    private let scrollHint = SetupFormLabel(text: NSAttributedString(string: ""), lines: 1)
    /// The viewport, present while the page needs vertical scrolling.
    package private(set) var viewport: NSScrollView?

    /// Creates the page's column at the current viewport size.
    package init(frame: NSRect, arrangement: SetupPageArrangement) {
        self.arrangement = arrangement
        super.init(frame: frame)
        wantsLayer = true
        contentColumn.wantsLayer = true
        addSubview(contentColumn)
    }

    /// The page is assembled in code.
    public required init?(coder: NSCoder) { nil }

    /// The page uses top-down coordinates.
    override public var isFlipped: Bool { true }

    /// Replaces the rows while retaining native controls and the existing decorations that move with them.
    package func install(_ rows: [SetupRow], retaining decorations: [NSView] = []) {
        self.rows = rows
        deviceGrantIndex = rows.firstIndex { $0.kind == .qrCode }
        var previous: SetupRowKind?
        for index in self.rows.indices {
            let kind = self.rows[index].kind
            self.rows[index].gap = if arrangement == .sheet {
                SetupPageMetrics.sheetGap(before: kind, after: previous)
            } else if arrangement == .step {
                SetupPageMetrics.stepGap(before: kind, after: previous)
            } else if deviceGrantIndex != nil {
                SetupPageMetrics.deviceGrantGap(before: kind, after: previous)
            } else {
                SetupPageMetrics.gap(before: kind, after: previous)
            }
            previous = kind
        }
        if arrangement == .centred, let header = self.rows.first, header.kind == .header,
            let following = self.rows.indices.dropFirst().first
        {
            let headerBottom = (SetupPageMetrics.headerCentre - header.height / 2).rounded() + header.height
            self.rows[following].gap = max(self.rows[following].gap, SetupPageMetrics.titleTop - headerBottom)
        }
        let shown = rows.flatMap(\.views)
        let kept = Set((shown + decorations).map(ObjectIdentifier.init))
        let children = contentColumn.subviews + footer.subviews
        let present = Set(children.map(ObjectIdentifier.init))
        for view in children where !kept.contains(ObjectIdentifier(view)) {
            view.removeFromSuperview()
        }
        for view in shown where !present.contains(ObjectIdentifier(view)) {
            contentColumn.addSubview(view)
        }
    }

    /// Applies the resolved page surface without rebuilding the native controls.
    package func applySurface(background: NSColor) {
        layer?.backgroundColor = background.cgColor
    }

    /// Position of the first row, anchored by the header centre or the title line.
    private var columnTop: CGFloat {
        if arrangement == .centred, let header = rows.first, header.kind == .header {
            return (SetupPageMetrics.headerCentre - header.height / 2).rounded()
        }
        if arrangement == .sheet {
            return SetupPageMetrics.sheetInset
        }
        let top = arrangement == .step ? SetupPageMetrics.stepTitleTop : SetupPageMetrics.titleTop
        guard let title = rows.firstIndex(where: { $0.kind == .title }) else {
            return top
        }
        return top - rows[..<title].reduce(0) { $0 + $1.gap + $1.height } - rows[title].gap
    }

    /// Full column height, including the clearance below the final row.
    package var requiredColumnHeight: CGFloat {
        columnTop + height(of: fittedRows) + columnClearance
    }

    /// The margin below the final row or pinned actions.
    private var columnClearance: CGFloat {
        if arrangement == .sheet {
            return SetupPageMetrics.sheetInset
        }
        return deviceGrantIndex == nil ? SetupPageMetrics.columnMargin : SetupPageMetrics.deviceGrantBottomMargin
    }

    /// Gives the manual code and its address space before fitting the QR plate to a short window.
    private var fittedRows: [SetupRow] {
        guard let index = deviceGrantIndex else {
            return rows
        }
        var fitted = rows
        let preferred = rows[index].height
        let minimum = min(preferred, SetupPageMetrics.minimumDeviceGrantSide)
        let occupied = columnTop + height(of: rows) - preferred + columnClearance
        fitted[index].height = min(preferred, max(minimum, bounds.height - occupied))
        return fitted
    }

    /// The column width after applying its variant's margins and cap.
    package var fittedColumnWidth: CGFloat {
        if arrangement == .sheet {
            return max(0, bounds.width - 2 * SetupPageMetrics.sheetInset)
        }
        if arrangement == .step {
            return min(SetupPageMetrics.stepColumnWidth, max(0, bounds.width - stepInset - SetupPageMetrics.sideMargin))
        }
        return min(SetupPageMetrics.columnWidth, max(0, bounds.width - 2 * SetupPageMetrics.sideMargin))
    }

    /// The sign-in title can overhang the column. A step title follows the column.
    package var fittedTitleWidth: CGFloat {
        if arrangement != .centred {
            return fittedColumnWidth
        }
        return min(SetupPageMetrics.titleWidth, max(0, bounds.width - 2 * SetupPageMetrics.sideMargin))
    }

    /// The step's leading inset relaxes at widths that cannot also fit the sign-in column.
    package var stepInset: CGFloat {
        let threshold = SetupPageMetrics.stepLeadingInset + SetupPageMetrics.columnWidth + SetupPageMetrics.sideMargin
        return bounds.width >= threshold ? SetupPageMetrics.stepLeadingInset : SetupPageMetrics.sideMargin
    }

    /// Fits the column and places each row. The callbacks bracket any move that could end field editing.
    package func layoutRows(willMoveColumn: () -> Void = {}, didMoveColumn: (Bool) -> Void = { _ in }) {
        let rows = fittedRows
        let needed = columnTop + height(of: rows) + columnClearance
        let overflows = needed > bounds.height
        let hasDeviceGrant = deviceGrantIndex != nil
        let actionRows = rows.reversed().prefix {
            $0.kind == .primary || $0.kind == .leading || (hasDeviceGrant && $0.kind == .notice)
        }.reversed()
        let actionHeight = height(of: actionRows)
        let pinsFooter = (keepsFooterInView || hasDeviceGrant) && overflows && !actionRows.isEmpty
            && bounds.height >= actionHeight + SetupPageMetrics.minimumRegistrationViewport
        let showsHint = overflows && hasDeviceGrant && deviceGrantScrollHint != nil
            && bounds.height >= SetupPageMetrics.minimumRegistrationViewport + SetupPageMetrics.deviceGrantScrollHintHeight
        let hintHeight = showsHint ? SetupPageMetrics.deviceGrantScrollHintHeight : 0
        let footerHeight = (pinsFooter ? actionHeight + columnClearance : 0) + hintHeight
        let movesColumn = overflows != (viewport != nil)
        if movesColumn {
            willMoveColumn()
            moveColumn(scrolling: overflows)
        }
        let needsFooter = pinsFooter || showsHint
        if needsFooter != subviews.contains(footer) {
            if needsFooter {
                addSubview(footer)
            } else {
                footer.removeFromSuperview()
            }
        }
        let pinned = pinsFooter ? rows.suffix(actionRows.count) : rows.suffix(0)
        let column = rows.dropLast(pinned.count)
        move(column, into: contentColumn)
        move(pinned, into: footer)
        if let viewport {
            viewport.scrollerStyle = hasDeviceGrant ? .legacy : .overlay
            viewport.autohidesScrollers = !hasDeviceGrant
            viewport.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - footerHeight)
            let bodyHeight = pinsFooter ? needed - actionHeight : needed
            contentColumn.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bodyHeight)
        } else {
            contentColumn.frame = bounds
        }
        if needsFooter {
            footer.frame = CGRect(x: 0, y: bounds.height - footerHeight, width: bounds.width, height: footerHeight)
        }
        let width = fittedColumnWidth
        let x = switch arrangement {
        case .step: stepInset
        case .sheet: SetupPageMetrics.sheetInset
        case .centred: ((bounds.width - width) / 2).rounded()
        }
        if showsHint, let deviceGrantScrollHint {
            if !footer.subviews.contains(scrollHint) {
                footer.addSubview(scrollHint)
            }
            scrollHint.attributedStringValue = deviceGrantScrollHint
            scrollHint.frame = CGRect(x: x, y: 0, width: width, height: hintHeight)
        } else {
            scrollHint.removeFromSuperview()
        }
        place(column, at: columnTop, x: x, width: width)
        place(pinned, at: hintHeight, x: x, width: width)
        if movesColumn {
            didMoveColumn(overflows)
        }
    }

    /// The existing rows' measured height, including the gap before each action.
    private func height(of rows: some Sequence<SetupRow>) -> CGFloat {
        rows.reduce(0) { $0 + $1.gap + $1.height }
    }

    /// Reparents only the views between the body and its short-window footer.
    private func move(_ rows: ArraySlice<SetupRow>, into container: NSView) {
        var present = Set(container.subviews.map(ObjectIdentifier.init))
        for row in rows {
            for view in row.views where present.insert(ObjectIdentifier(view)).inserted {
                container.addSubview(view)
            }
        }
    }

    /// Uses the same row measures in the scrolling column and the pinned footer.
    private func place(_ rows: ArraySlice<SetupRow>, at top: CGFloat, x: CGFloat, width: CGFloat) {
        var y = top
        for row in rows {
            y += row.gap
            row.place(CGRect(x: x, y: y, width: width, height: row.height))
            y += row.height
        }
    }

    /// Scrolls the field or next action fully into view if it belongs to the scrolling column.
    package func reveal(_ view: NSView) {
        if viewport != nil, view.isDescendant(of: contentColumn) {
            view.scrollToVisible(view.bounds)
        }
    }

    /// Returns an overflowing page to the start of its column.
    package func scrollToTop() {
        guard let viewport else {
            return
        }
        viewport.contentView.scroll(to: .zero)
        viewport.reflectScrolledClipView(viewport.contentView)
    }

    /// Moves the intact column between the page and its transparent overlay viewport.
    private func moveColumn(scrolling: Bool) {
        contentColumn.removeFromSuperview()
        if scrolling {
            let scroll = NSScrollView()
            scroll.automaticallyAdjustsContentInsets = false
            scroll.contentInsets = NSEdgeInsetsZero
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.scrollerStyle = .overlay
            scroll.autohidesScrollers = true
            addSubview(scroll)
            scroll.documentView = contentColumn
            viewport = scroll
        } else {
            viewport?.documentView = nil
            viewport?.removeFromSuperview()
            viewport = nil
            addSubview(contentColumn)
        }
    }
}

/// A transparent container for the column's children in top-down coordinates.
package final class SetupColumnView: NSView {
    /// Rows measure from the top of the viewport.
    override package var isFlipped: Bool { true }
}
