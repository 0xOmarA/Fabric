public import AppKit

/// The recipient field's person, address and unmatched chips share one interactive face.
open class RecipientTokenView: ComposerSurfacePlate {
    /// The Remove and address symbols have the same point size.
    package static let glyphSize: CGFloat = 12
    /// The gap between chip parts is also their trailing clearance.
    private static let inset: CGFloat = 8
    /// Recipient chips take less horizontal space than attachment cards.
    private static let radius: CGFloat = 4
    /// Remove retains a 20 pt native target within the recipient chip.
    private static let removeSide = ComposerAttachmentMetrics.removeSide
    /// Backspace selects the token with a stronger outline before a second press removes it.
    private static let selectedEdge: CGFloat = 2
    /// Opens the host's menu without changing the native token field.
    package var onClick: (() -> Void)?
    /// Removes just this chip.
    package var onRemove: (() -> Void)?
    /// The chip's distinct native Remove action.
    package let removeButton: ContentButtonView
    /// A narrower field can substitute a shorter visible label while keeping the spoken name.
    package let titleField: NSTextField
    /// Selecting the last chip keeps its normal fill and replaces its outline.
    package var selectionInk: NSColor? {
        didSet { outlineWidth = selectionInk == nil ? ComposerFieldMetrics.edge : Self.selectedEdge }
    }

    /// Installs the leading portrait or address glyph, native action and spoken content.
    package init(
        title: String, spokenName: String, help: String?, font: NSFont, ink: NSColor, leading: NSView?, flushLeading: Bool,
        removeImage: NSImage?, removeLabel: String, maximumTitleWidth: CGFloat? = nil, height: CGFloat = PeopleTokenLayout.height,
        insets: (leading: CGFloat, trailing: CGFloat)? = nil, palette: @escaping () -> (fill: NSColor?, edge: NSColor?)
    ) {
        removeButton = ContentButtonView(
            .icon(removeImage, removeLabel), metrics: ContentButtonMetrics(
                height: Self.removeSide, radius: Self.radius, padding: 0, outlineWidth: 0, fixedWidth: Self.removeSide)
        ) { _, _, _ in ContentButtonColours(fill: nil, ink: ink) }
        titleField = NSTextField(labelWithString: title)
        super.init(radius: Self.radius, colours: palette)
        colours = { [weak self] in
            let face = palette()
            return (face.fill, self?.selectionInk ?? face.edge)
        }
        translatesAutoresizingMaskIntoConstraints = false
        let name = titleField
        name.font = font
        name.textColor = ink
        name.translatesAutoresizingMaskIntoConstraints = false
        name.maximumNumberOfLines = 1
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.lineBreakMode = .byTruncatingTail
        removeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        removeButton.setContentHuggingPriority(.required, for: .horizontal)
        if let maximumTitleWidth {
            name.widthAnchor.constraint(lessThanOrEqualToConstant: maximumTitleWidth).isActive = true
        }
        let row = NSStackView(views: [leading, name, removeButton].compactMap(\.self))
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = Self.inset
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets?.leading ?? (flushLeading ? 0 : Self.inset)),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(insets?.trailing ?? Self.inset)),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        removeButton.target = self
        removeButton.action = #selector(removePressed)
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(spokenName)
        toolTip = help
        setAccessibilityHelp(help)
    }

    /// A mouse press on the chip opens its menu.
    override public func mouseDown(with event: NSEvent) { onClick?() }

    /// VoiceOver presses the same menu target as a pointer.
    override public func accessibilityPerformPress() -> Bool {
        onClick?()
        return onClick != nil
    }

    /// A pointer, Space or accessibility press on Remove invokes the shared native action.
    @objc private func removePressed() { onRemove?() }
}
