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
    /// The distance from a refusal to its action.
    package static let retryGap: CGFloat = 8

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

/// A native scrolling body inside a C67 sheet. The title and actions stay outside its viewport.
package final class AppKitFormResultsViewport: NSScrollView {
    /// The initial parent height while a result sheet has no window.
    package static let defaultParentHeight: CGFloat = 640
    /// The form never takes more than this fraction of the parent window's content height.
    private static let parentFraction: CGFloat = 0.8
    /// The scrolling column is measured independently from the title and actions.
    private let column = AppKitFormLayout.column([], spacing: 0)
    /// The constraint recording the current viewport height.
    private var heightRule: NSLayoutConstraint?
    /// C67's non-scrolling height, measured from the containing sheet before it is shown.
    package var sheetChromeHeight: CGFloat = 0

    /// An empty result column.
    package init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        let document = Document()
        document.translatesAutoresizingMaskIntoConstraints = false
        documentView = document
        document.addSubview(column)
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: contentView.topAnchor),
            column.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            column.topAnchor.constraint(equalTo: document.topAnchor),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        let heightRule = heightAnchor.constraint(equalToConstant: 0)
        heightRule.isActive = true
        self.heightRule = heightRule
    }

    /// Result bodies are built from the current form's rows.
    package required init?(coder: NSCoder) { nil }

    /// The body height measured by the hosting form.
    package var visibleHeight: CGFloat { heightRule?.constant ?? 0 }

    /// The mounted rows in the submitted order.
    package var rows: [NSView] { column.arrangedSubviews }

    /// Changes result views while keeping the current scroll position when it still exists.
    package func show(_ rows: [NSView], parentHeight: CGFloat) {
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

    /// Fits short results naturally and keeps the final row reachable when the body exceeds the available height.
    package func fit(inParent height: CGFloat) {
        let available = max(0, floor(height * Self.parentFraction) - sheetChromeHeight)
        let nextHeight = min(available, column.fittingSize.height)
        if nextHeight != heightRule?.constant {
            heightRule?.constant = nextHeight
        }
    }

    /// The list scrolls from its first result toward the last.
    private final class Document: NSView {
        /// Top-left coordinates for the document.
        override var isFlipped: Bool { true }
    }
}
