public import AppKit

/// The rounded in-window card used by a composer's grid picker.
open class ComposerPickerCard: NSView {
    /// Sharpens the outside edge on the half-point grid.
    private static let inset: CGFloat = 0.5
    /// Matches the compact menu card.
    private static let radius: CGFloat = 8
    /// Resolves the card's existing role as the picker changes appearance.
    private let fill: () -> NSColor
    /// The optional perimeter ink for a picker over another card.
    private let edge: (() -> NSColor)?

    /// Surrounds a picker with a card and its native shadow.
    package init(size: CGSize, shadow: NSShadow, edge: (() -> NSColor)? = nil, fill: @escaping () -> NSColor) {
        self.fill = fill
        self.edge = edge
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        self.shadow = shadow
    }

    /// Pickers install this card in code.
    public required init?(coder: NSCoder) { nil }

    /// Lays out the picker's bands from the top.
    override public var isFlipped: Bool { true }

    /// Draws one card beneath the live grid and controls.
    override public func draw(_ dirtyRect: NSRect) {
        fill().setFill()
        let frame = bounds.insetBy(dx: Self.inset, dy: Self.inset)
        let outline = NSBezierPath(roundedRect: frame, xRadius: Self.radius, yRadius: Self.radius)
        outline.fill()
        if let edge {
            edge().setStroke()
            outline.lineWidth = 1
            outline.stroke()
        }
    }

    /// Repaints the card when its appearance changes.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Anchors a native composer picker without replacing the platform's popover material or focus behavior.
package enum ComposerPickerPopover {
    /// Creates a native transient popover before its owner opens it.
    package static func make(content: NSViewController, size: CGSize, delegate: any NSPopoverDelegate) -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = content
        popover.contentSize = size
        popover.delegate = delegate
        return popover
    }

    /// Anchors the grid to the upper edge of its actual tool button.
    package static func upperEdge(of anchor: NSView) -> NSRectEdge {
        anchor.isFlipped ? .minY : .maxY
    }
}

/// Assembles the native labels and search chrome used by the grid picker.
package enum ComposerPickerText {
    /// The title and search point size.
    package static let titleSize: CGFloat = 13
    /// The metadata, preview and explanation point size.
    package static let detailSize: CGFloat = 12
    /// The search field's outer corners.
    package static let searchRadius: CGFloat = 6
    /// The disclosure's shield symbol fits beside the sentence.
    package static let disclosureSymbolSize: CGFloat = 11
    /// The measured space taken by the disclosure's shield and its gap.
    package static let disclosureLeading: CGFloat = 18

    /// A native label keeps the picker's ink, line and alignment together.
    package static func label(font: NSFont, ink: NSColor, wrapping: Bool = false, centered: Bool = false, text: String = "") -> NSTextField {
        let label = wrapping ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        label.font = font
        label.textColor = ink
        if !wrapping {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
        }
        if centered { label.alignment = .center }
        return label
    }

    /// Styles the host's native search control without replacing its accessibility routing.
    package static func configureSearch(_ field: NSTextField, placeholder: String, font: NSFont, ink: NSColor, placeholderInk: NSColor) {
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = ink
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: font, .foregroundColor: placeholderInk])
        field.setAccessibilityLabel(placeholder)
        field.cell?.setAccessibilityLabel(placeholder)
        field.cell?.isScrollable = true
    }

    /// Applies the disclosure face to the host's existing native key-loop action.
    package static func configureDisclosure(_ button: NSButton, text: String, font: NSFont, ink: NSColor, image: NSImage?, help: String) {
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.attributedTitle = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
        button.cell?.wraps = true
        button.cell?.lineBreakMode = .byWordWrapping
        button.image = image
        button.imagePosition = .imageLeading
        button.alignment = .left
        button.contentTintColor = ink
        button.setAccessibilityElement(true)
        button.setAccessibilityLabel(text)
        button.setAccessibilityRole(.disclosureTriangle)
        button.setAccessibilityHelp(help)
        button.cell?.setAccessibilityLabel(text)
        button.cell?.setAccessibilityRole(.disclosureTriangle)
        button.cell?.setAccessibilityHelp(help)
    }

    /// The native tone choice shares the platform's button tracking and accessible activation.
    package static func toneChoice(_ title: String, font: NSFont, name: String, target: AnyObject, action: Selector) -> NSButton {
        let button = ActionButtonView(frame: .zero)
        button.title = title
        button.font = font
        button.target = target
        button.action = action
        button.isBordered = false
        button.setAccessibilityLabel(name)
        button.cell?.setAccessibilityLabel(name)
        return button
    }

    /// Places a decorative hand beside the toggle's own native title.
    package static func showTone(_ glyph: String, glyphFont: NSFont, title: String, titleFont: NSFont, ink: NSColor, in button: NSButton) {
        let attributes: [NSAttributedString.Key: Any] = [.font: glyphFont]
        let text = NSAttributedString(string: glyph, attributes: attributes)
        let size = text.size()
        let space = NSAttributedString(string: " ", attributes: attributes).size().width
        button.image = NSImage(size: CGSize(width: (size.width + space).rounded(.up), height: size.height.rounded(.up)), flipped: false) { _ in
            text.draw(at: .zero)
            return true
        }
        button.imagePosition = .imageLeading
        button.attributedTitle = NSAttributedString(string: title, attributes: [.font: titleFont, .foregroundColor: ink])
        button.setAccessibilityLabel(title)
        button.cell?.setAccessibilityLabel(title)
    }
}
