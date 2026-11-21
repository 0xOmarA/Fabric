public import AppKit

/// The Find members search field in DESIGN §3.13.5 and channel-header/041.
nonisolated package enum MemberLookupFieldMetrics {
    /// Gap below the sheet tabs.
    package static let top: CGFloat = 17
    /// The same 36 pt field and 8 pt corners as other one-line editing controls.
    package static let height = TextFieldChromeVariant.lineHeight
    /// Gap between the field and the table.
    package static let gap: CGFloat = 8
    /// The measured plate radius.
    package static let radius = TextFieldChromeVariant.radius
    /// The initial text measure before the sheet sets its actual width.
    package static let initialWidth: CGFloat = 520
    /// The magnifier's optical start.
    package static let glyphInset: CGFloat = 11.5
    /// The native text rect starts one label inset before the drawn text's edge.
    package static let editorInset: CGFloat = 35
    /// Optically centres the type in the plate.
    package static let textDrop: CGFloat = 1.5
    /// The cancel icon and its trailing clearance.
    package static let cancelSide: CGFloat = 16
    /// The space after the cancel target.
    package static let cancelTrailing: CGFloat = 10
    /// Between the editor and its native cancel button.
    package static let editClearance: CGFloat = 4
    /// The outline stays fully inside the field.
    package static let stroke: CGFloat = 1
    /// The placeholder's share of the field foreground.
    package static let placeholderAlpha: CGFloat = 0.85

    /// The editor and the placeholder use the same rectangle, even when the search is already active.
    package static func editorFrame(in frame: CGRect, lineHeight: CGFloat, cancel: CGRect) -> CGRect {
        let trailing = cancel.isEmpty ? frame.maxX - cancelTrailing : cancel.minX - editClearance
        return CGRect(x: frame.minX + editorInset, y: frame.minY + ((frame.height - lineHeight) / 2).rounded() + textDrop,
                      width: max(trailing - frame.minX - editorInset, 0), height: lineHeight)
    }

    /// Leaves the native cancel button in the same spot for mouse and keyboard.
    package static func cancelFrame(in frame: CGRect) -> CGRect {
        CGRect(x: frame.maxX - cancelTrailing - cancelSide, y: frame.minY + ((frame.height - cancelSide) / 2).rounded(),
               width: cancelSide, height: cancelSide)
    }
}

/// A native search field whose outline, glyph and focus ring have one measured geometry.
open class MemberLookupField: NSSearchField {
    /// The current palette, with the glyph tinted when drawn.
    package struct Palette {
        /// Text and magnifier.
        package let ink: NSColor
        /// The field background.
        package let fill: NSColor
        /// The outline's colour.
        package let edge: NSColor
        /// The text role with the placeholder's opacity.
        package let placeholder: NSColor

        /// Resolves the native search field's semantic colours.
        package init(ink: NSColor, fill: NSColor, edge: NSColor, placeholder: NSColor) {
            self.ink = ink
            self.fill = fill
            self.edge = edge
            self.placeholder = placeholder
        }
    }

    /// Maps the field's current effective appearance to its measured roles.
    private let palette: (NSAppearance) -> Palette
    /// Builds the native magnifier in the active foreground colour.
    private let magnifier: (NSColor) -> NSImage?
    /// The words drawn through the native search cell.
    private var placeholder = ""

    /// Installs the native field with its standard search editing flags.
    package init(
        editorFont: NSFont, editorCell: NSSearchFieldCell? = nil, palette: @escaping (NSAppearance) -> Palette, magnifier: @escaping (NSColor) -> NSImage?
    ) {
        self.palette = palette
        self.magnifier = magnifier
        let metrics = MemberLookupFieldMetrics.self
        super.init(frame: CGRect(x: 0, y: 0, width: metrics.initialWidth, height: metrics.height))
        if let editorCell {
            cell = editorCell
        }
        isBezeled = false
        isBordered = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        focusRingType = .exterior
        font = editorFont
        usesSingleLineMode = true
        cell?.wraps = false
        cell?.isScrollable = true
        applyColours()
    }

    /// The field is supplied a palette in code.
    public required init?(coder: NSCoder) { nil }

    /// An attributed placeholder draws without changing the search cell's native text editor.
    override public var placeholderString: String? {
        get { placeholder }
        set {
            placeholder = newValue ?? ""
            applyColours()
        }
    }

    /// Refreshes colours when the field's host appearance changes.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// Resolves the current text palette independently from the field's edit state.
    package func applyColours() {
        let colours = palette(effectiveAppearance)
        textColor = colours.ink
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: colours.placeholder]
        if let font {
            attributes[.font] = font
        }
        placeholderAttributedString = NSAttributedString(string: placeholder, attributes: attributes)
        needsDisplay = true
    }

    /// Draws one face and its glyph behind the native cell.
    override public func draw(_ dirtyRect: NSRect) {
        let metrics = MemberLookupFieldMetrics.self
        let colours = palette(effectiveAppearance)
        let half = metrics.stroke / 2
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: half, dy: half), xRadius: metrics.radius, yRadius: metrics.radius)
        colours.fill.setFill()
        shape.fill()
        colours.edge.setStroke()
        shape.lineWidth = metrics.stroke
        shape.stroke()
        if let glyph = magnifier(colours.ink) {
            let size = glyph.size
            let rect = CGRect(x: metrics.glyphInset, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            glyph.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        super.draw(dirtyRect)
    }

    /// Native keyboard focus follows the corners of the visible field.
    override public func drawFocusRingMask() {
        let radius = MemberLookupFieldMetrics.radius
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    /// The input focus targets its full visible bounds.
    override public var focusRingMaskBounds: NSRect { bounds }
}
