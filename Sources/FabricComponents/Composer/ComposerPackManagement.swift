package import AppKit

/// The manage-packs sheet and its image-pack rows use one measured layout.
package enum ComposerPackManagement {
    /// The sheet's measured width.
    package static let width: CGFloat = 420
    /// A pack row fits two lines and its own Remove action.
    package static let rowHeight: CGFloat = 44
    /// The picture shares the picker header's measured side.
    package static let pictureSide = ComposerStickerFrames.headerAvatar
    /// The inset along the sheet's edges.
    private static let inset: CGFloat = 20
    /// The size of the header above the explanation.
    package static let titleSize: CGFloat = 17
    /// The pack name.
    package static let nameSize: CGFloat = 14
    /// The interior stays the same width as the rows.
    package static let contentWidth = width - 2 * inset
    /// Separation above the subtitle.
    private static let subtitleGap: CGFloat = 4
    /// Keeps a read error and its retry button close together.
    package static let feedbackGap: CGFloat = 8
    /// Space around the list and footer.
    private static let gap: CGFloat = 12
    /// Keeps the pack's room label clear of Remove.
    private static let actionGap: CGFloat = 8
    /// Leaves room for headings, local failure copy and Done in a short modal window.
    private static let sheetChromeHeight: CGFloat = 168

    /// The rows may grow below the viewport while Done stays in the sheet's fixed footer.
    package static func viewportHeight(documentHeight: CGFloat, availableHeight: CGFloat) -> CGFloat {
        min(documentHeight, max(availableHeight - sheetChromeHeight, rowHeight))
    }

    /// Creates an ordinary native button or the sheet's default action.
    package static func action(_ title: String, isDefault: Bool = false) -> ActionButtonView {
        let button = ActionButtonView(frame: .zero)
        button.title = title
        button.isBordered = true
        button.bezelStyle = .push
        button.controlSize = isDefault ? .regular : .small
        button.setDefaultAction(isDefault)
        return button
    }

    /// Mounts the heading, populated list or empty state and the native default button.
    package static func sheet(heading: NSView, caption: NSView, list: NSView, empty: NSView, status: NSView, done: NSView) -> NSStackView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [spacer, done])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        let column = AppKitFormLayout.column([heading, caption, status, list, empty, footer], spacing: gap)
        column.edgeInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        column.setCustomSpacing(subtitleGap, after: heading)
        column.widthAnchor.constraint(equalToConstant: width).isActive = true
        list.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        status.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        return column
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

    /// Installs an unadorned native scroll area.
    package init() {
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
        rows.frame.size = CGSize(width: ComposerPackManagement.contentWidth, height: height)
        isHidden = count == 0
    }
}
