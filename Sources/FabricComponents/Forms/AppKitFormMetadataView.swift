package import AppKit

/// The supported widths of the administration form when hosted over a person or a room.
nonisolated package enum ServerAdministrationLayout {
    /// The ordinary sheet width.
    package static let preferredWidth: CGFloat = 480
    /// The narrow form still fits the title and switch column.
    package static let minimumWidth: CGFloat = 320

    /// Fits the placement without allowing a wider window to stretch a row.
    package static func width(in available: CGFloat) -> CGFloat {
        min(Self.preferredWidth, max(Self.minimumWidth, available))
    }
}

/// A device connection with optional metadata and complete native tooltips for clipped values.
package final class AppKitFormMetadataView: NSView {
    /// A metadata line's pitch under a Details title.
    private static let detailPitch: CGFloat = 18
    /// The heading's line, kept apart from the details cards' Slack-matched line.
    private static let headingLine: CGFloat = 22

    /// The heading, often an address that is distinct at both ends.
    package let heading: NSTextField
    /// The last activity, when the server reported it.
    package let activity: NSTextField?
    /// The client identifier, even when the last activity is unknown.
    package let detail: NSTextField?

    /// Keeps available metadata in order with no empty rows.
    package init(title: String, date: String?, detail: String?, titleFont: NSFont, detailFont: NSFont, ink: NSColor, detailInk: NSColor) {
        heading = Self.makeLine(title, font: titleFont, ink: ink)
        activity = date.map { Self.makeLine($0, font: detailFont, ink: detailInk) }
        self.detail = detail.map { Self.makeLine($0, font: detailFont, ink: detailInk) }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let metadata = [activity, self.detail].compactMap { $0 }
        let labels = [heading] + metadata
        let text = AppKitFormLayout.column(labels, spacing: 0)
        addSubview(text)
        NSLayoutConstraint.activate(labels.map { $0.widthAnchor.constraint(equalTo: text.widthAnchor) })
        NSLayoutConstraint.activate(metadata.map { $0.heightAnchor.constraint(equalToConstant: Self.detailPitch) })
        NSLayoutConstraint.activate([
            heading.heightAnchor.constraint(equalToConstant: Self.headingLine),
            text.topAnchor.constraint(equalTo: topAnchor),
            text.leadingAnchor.constraint(equalTo: leadingAnchor),
            text.trailingAnchor.constraint(equalTo: trailingAnchor),
            text.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(labels.map(\.stringValue).joined(separator: ", "))
    }

    /// Session fields are supplied by the server after a read.
    package required init?(coder: NSCoder) { nil }

    /// Shortens the middle visually while keeping the original value in its tooltip.
    private static func makeLine(_ value: String, font: NSFont, ink: NSColor) -> NSTextField {
        let line = NSTextField(wrappingLabelWithString: value)
        line.font = font
        line.textColor = ink
        line.translatesAutoresizingMaskIntoConstraints = false
        line.maximumNumberOfLines = 1
        line.lineBreakMode = .byTruncatingMiddle
        line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line.toolTip = value
        line.setAccessibilityElement(false)
        line.cell?.setAccessibilityElement(false)
        return line
    }
}
