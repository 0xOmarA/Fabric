package import AppKit

/// The manage-packs sheet and its image-pack rows use one measured layout.
package enum ComposerPackManagement {
    /// The sheet's measured width.
    package static let width: CGFloat = 420
    /// A pack row fits two lines and its own Remove action.
    package static let rowHeight: CGFloat = 44
    /// The picture shares the picker header's measured side.
    package static let pictureSide = ComposerStickerFrames.headerAvatar
    /// The pack name.
    package static let nameSize: CGFloat = 14
    /// Keeps a read error and its retry button close together.
    package static let feedbackGap: CGFloat = 8
    /// Space around the list and footer.
    private static let gap: CGFloat = 12
    /// Keeps the pack's room label clear of Remove.
    private static let actionGap: CGFloat = 8
    /// Leaves room for headings, local failure copy and Done in a short modal window.
    private static let sheetChromeHeight: CGFloat = 206

    /// The rows may grow below the viewport while Done stays in the sheet's fixed footer. The viewport holds whole rows,
    /// so no row is cut at its edge (ledger V2N-9).
    package static func viewportHeight(documentHeight: CGFloat, availableHeight: CGFloat) -> CGFloat {
        let wholeRows = ((availableHeight - sheetChromeHeight) / rowHeight).rounded(.down) * rowHeight
        return min(documentHeight, max(wholeRows, rowHeight))
    }

    /// The native row action stays distinct from the modal's primary action.
    package static func action(_ title: String) -> ActionButtonView {
        let button = ActionButtonView(frame: .zero)
        button.title = title
        button.isBordered = true
        button.bezelStyle = .push
        button.controlSize = .small
        return button
    }

    /// Fits the image, two lines and native Remove button in the pack row.
    package static func place(in bounds: CGRect, images: [NSView], name: NSView, source: NSView, remove: NSButton) {
        let side = pictureSide
        let portrait = CGRect(x: 0, y: (bounds.height - side) / 2, width: side, height: side)
        for image in images { image.frame = portrait }
        let removeSize = remove.fittingSize
        remove.frame = CGRect(x: bounds.width - removeSize.width, y: (bounds.height - removeSize.height) / 2, width: removeSize.width, height: removeSize.height)
        let labelStart = side + gap
        let textWidth = max(remove.frame.minX - labelStart - actionGap, 0)
        name.frame = CGRect(x: labelStart, y: bounds.height / 2, width: textWidth, height: 18)
        source.frame = CGRect(x: labelStart, y: bounds.height / 2 - 16, width: textWidth, height: 15)
    }
}

/// Caps the visible pack list independently of the sheet's heading, feedback and Done.
package final class ComposerPackList: NSScrollView {
    /// Each live row remains mounted in the native scroll document.
    package let rows = AppKitFormLayout.column([], spacing: 0)
    /// The measured viewport is independent of its document's full height.
    private lazy var viewport = heightAnchor.constraint(equalToConstant: 0)

    /// Width supplied by the sheet's shared body column.
    private let rowWidth: CGFloat

    /// Installs an unadorned native scroll area.
    package init(rowWidth: CGFloat) {
        self.rowWidth = rowWidth
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        rows.translatesAutoresizingMaskIntoConstraints = true
        documentView = rows
        viewport.isActive = true
    }

    /// The sheet installs its list in code.
    package required init?(coder: NSCoder) { nil }

    /// Keeps every row accessible while capping the viewport to the current sheet height.
    package func fit(count: Int, availableHeight: CGFloat) {
        let height = CGFloat(count) * ComposerPackManagement.rowHeight
        viewport.constant = ComposerPackManagement.viewportHeight(documentHeight: height, availableHeight: availableHeight)
        rows.frame.size = CGSize(width: rowWidth, height: height)
        isHidden = count == 0
        // The list opens at its first row. Its stack of rows is not flipped, so the clip's origin is the list's foot:
        // left alone it opened at the last rows with a row cut under the sentence (ledger V2N-9).
        let top = rows.isFlipped ? 0 : max(height - viewport.constant, 0)
        contentView.scroll(to: NSPoint(x: 0, y: top))
        reflectScrolledClipView(contentView)
    }
}
