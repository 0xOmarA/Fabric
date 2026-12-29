package import AppKit

/// Add People's C67 result row. The app supplies the portrait, name, status and actions.
@MainActor
package enum InviteResultRowLayout {
    /// The minimum pitch, allowing a wrapped hint to gain height.
    package static let pitch: CGFloat = 44
    /// A person's portrait or the email tile.
    package static let pictureSide: CGFloat = 28
    /// The size of the sender name.
    package static let nameSize: CGFloat = 14
    /// The size of the active invitation's busy sign.
    package static let progressSize: CGFloat = 14
    /// The compact retry control's height.
    package static let retryHeight: CGFloat = 24
    /// The gap between the result row's name and hint.
    package static let hintGap: CGFloat = 2
    /// The distance from a trailing status glyph to its label.
    package static let statusGap: CGFloat = 4

    /// Aligns the measured picture, text and result while reserving the trailing action's full intrinsic width.
    package static func install(in row: NSView, picture: NSView, text: NSView, status: NSView) {
        row.translatesAutoresizingMaskIntoConstraints = false
        picture.translatesAutoresizingMaskIntoConstraints = false
        for part in [picture, text, status] { row.addSubview(part) }
        status.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: pitch),
            picture.widthAnchor.constraint(equalToConstant: pictureSide),
            picture.heightAnchor.constraint(equalToConstant: pictureSide),
            picture.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            picture.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: picture.trailingAnchor, constant: 10),
            text.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            text.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 6),
            text.trailingAnchor.constraint(lessThanOrEqualTo: status.leadingAnchor, constant: -12),
            status.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            status.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
    }
}

/// A native scrolling body inside a C67 sheet. Editing, progress and results keep the title and actions visible.
package final class AppKitFormViewport: NSScrollView {
    /// The height of New Group or Room's people step, which leaves room for the picker's suggestions.
    package static let steppedSheetHeight: CGFloat = 398
    /// The viewport's height contract in the surrounding C67 sheet.
    package enum Sizing {
        /// Short content determines the height up to the parent-window limit.
        case fitParent
        /// The sheet fixes its outer height and lets the viewport take the space between title and actions.
        case fillSheet
    }

    /// The overflow a visible form control needs inside its scrolling clip.
    package enum Contents {
        /// Ordinary rows fit their alignment rectangles.
        case rows
        /// Editors preserve their focus halos and the attached suggestions' overhang.
        case fields
    }

    /// Horizontal room outside a field's alignment rectangle for its attached suggestions.
    private let fieldOverhang: CGFloat
    /// Vertical room around the first and last field's focus halo.
    private let fieldHalo: CGFloat

    /// The initial parent height while a result sheet has no window.
    package static let defaultParentHeight: CGFloat = 640
    /// The form never takes more than this fraction of the parent window's content height.
    private static let parentFraction: CGFloat = 0.8
    /// The scrolling column is measured independently from the title and actions.
    private let column: NSStackView?
    /// The natural height of a table placement, where AppKit lays out the document itself.
    private let preferredTableHeight: CGFloat?
    /// The constraint recording the current viewport height.
    private var heightRule: NSLayoutConstraint?
    /// C67's non-scrolling height, measured from the containing sheet before it is shown.
    package var sheetChromeHeight: CGFloat = 0

    /// An empty scrolling column with the spacing and sizing of its placement.
    package init(spacing: CGFloat = 0, sizing: Sizing = .fitParent, contents: Contents = .rows) {
        let column = AppKitFormLayout.column([], spacing: spacing)
        self.column = column
        preferredTableHeight = nil
        fieldOverhang = contents == .fields ? RecipientSuggestionsSurface.overhang : 0
        fieldHalo = contents == .fields ? ComponentSlackFocus.halo : 0
        super.init(frame: .zero)
        configureScroll()
        if contents == .fields {
            scrollerStyle = .overlay
        }
        let document = FlippedContainerView()
        document.translatesAutoresizingMaskIntoConstraints = false
        documentView = document
        document.addSubview(column)
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: contentView.topAnchor),
            column.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: fieldOverhang),
            column.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -fieldOverhang),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: fieldHalo),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -fieldHalo)
        ])
        if case .fitParent = sizing {
            constrainHeight(0)
        }
    }

    /// A sheet viewport whose native table owns the full list of scrollable rows.
    package init(table: NSTableView, preferredHeight: CGFloat) {
        column = nil
        preferredTableHeight = preferredHeight
        fieldHalo = 0
        fieldOverhang = 0
        super.init(frame: .zero)
        configureScroll()
        documentView = table
        constrainHeight(preferredHeight)
    }

    /// Uses the native scrolling affordances for the dialog's current content.
    private func configureScroll() {
        translatesAutoresizingMaskIntoConstraints = false
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
    }

    /// Installs the height that can shrink while the sheet keeps its title and actions.
    private func constrainHeight(_ height: CGFloat) {
        let rule = heightAnchor.constraint(equalToConstant: height)
        rule.isActive = true
        heightRule = rule
    }

    /// Reveal the active field with its focus halo, caption and hint where they fit.
    package func reveal(_ field: NSTextField) {
        guard let documentView else { return }
        let box = documentView.convert(field.bounds, from: field)
        let target = box.insetBy(dx: 0, dy: -44).intersection(documentView.bounds)
        guard !target.isEmpty, !documentVisibleRect.contains(target) else { return }
        documentView.scrollToVisible(target)
    }

    /// Let the scroll view give up height before the pinned header or footer compresses.
    /// The height rule still records the natural size for a later, taller window.
    package func limitSheet(_ sheet: NSView, to height: CGFloat) -> NSLayoutConstraint? {
        guard let heightRule else { return nil }
        heightRule.isActive = false
        heightRule.priority = NSLayoutConstraint.Priority(749)
        let limit = sheet.heightAnchor.constraint(lessThanOrEqualToConstant: height)
        NSLayoutConstraint.activate([heightRule, limit])
        return limit
    }

    /// Result bodies are built from the current form's rows.
    package required init?(coder: NSCoder) { nil }

    /// The column aligns with the sheet while the clipping boundary leaves room for the field decoration.
    override package var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: 0, left: fieldOverhang, bottom: 0, right: fieldOverhang)
    }

    /// The body height measured by the hosting form.
    package var visibleHeight: CGFloat { heightRule?.constant ?? 0 }

    /// The rows' own height, before the parent's limit applies.
    package var naturalHeight: CGFloat {
        if let preferredTableHeight, let table = documentView as? NSTableView {
            let rowCount = max(1, table.numberOfRows)
            return min(preferredTableHeight, CGFloat(rowCount) * (table.rowHeight + table.intercellSpacing.height))
        }
        return (column?.fittingSize.height ?? 0) + 2 * fieldHalo
    }

    /// The most height a form takes in a parent window whose content is `height` tall.
    package static func formHeight(inParent height: CGFloat) -> CGFloat {
        floor(height * parentFraction)
    }

    /// The mounted rows in the submitted order.
    package var rows: [NSView] { column?.arrangedSubviews ?? [] }

    /// Changes result views while keeping the current scroll position when it still exists.
    package func show(_ rows: [NSView], parentHeight: CGFloat) {
        guard let column else { return }
        let origin = contentView.bounds.origin
        let old = column.arrangedSubviews
        for row in old where !rows.contains(where: { $0 === row }) {
            row.removeFromSuperview()
        }
        for (index, row) in rows.enumerated() where !old.contains(where: { $0 === row }) {
            column.insertArrangedSubview(row, at: index)
            row.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        fit(inParent: parentHeight)
        layoutSubtreeIfNeeded()
        contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: origin, size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
    }

    /// Measures the current visible chrome so a new wrapping notice takes room only from the viewport.
    package func fit(in sheet: NSView, parentHeight: CGFloat) {
        sheetChromeHeight = max(0, sheet.fittingSize.height - visibleHeight)
        fit(inParent: parentHeight)
    }

    /// Fits the viewport to its rows as laid out at its width, where wrapping lines take their real height.
    package func fitLaidOut(inParent height: CGFloat, wholeRows: Bool = false) {
        guard let heightRule, let column else { return }
        layoutSubtreeIfNeeded()
        let available = max(0, Self.formHeight(inParent: height) - sheetChromeHeight)
        guard wholeRows, let documentView else {
            heightRule.constant = min(available, column.frame.height + 2 * fieldHalo)
            return
        }
        // Addresses can wrap to different heights. End the first page on a
        // whole row and leave just enough space to start the last page on one.
        let frames = column.arrangedSubviews.map { $0.convert($0.bounds, to: documentView) }
        let height = frames.last(where: { $0.maxY <= available })?.maxY ?? available
        let end = max(0, (frames.last?.maxY ?? 0) - height)
        let padding = (frames.first(where: { $0.minY >= end })?.minY ?? end) - end
        if column.edgeInsets.bottom != padding { column.edgeInsets.bottom = padding }
        if heightRule.constant != height { heightRule.constant = height }
    }

    /// Fits short results naturally and keeps the final row reachable when the body exceeds the available height.
    package func fit(inParent height: CGFloat) {
        guard let heightRule else { return }
        let available = max(0, Self.formHeight(inParent: height) - sheetChromeHeight)
        let nextHeight = min(available, naturalHeight)
        if nextHeight != heightRule.constant {
            heightRule.constant = nextHeight
        }
    }
}
