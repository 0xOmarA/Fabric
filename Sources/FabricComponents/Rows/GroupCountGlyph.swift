package import AppKit

/// The compact group avatar and its opaque number chip, layered in AppKit view order.
package final class GroupCountGlyph: NSView {
    /// The portrait's share of the compact glyph's measured slot.
    private nonisolated static let portraitShare: CGFloat = 0.70
    /// The chip's share of the same slot.
    private static let chipShare: CGFloat = 0.65
    /// The chip uses the compact tile's rounded corner proportion.
    private static let cornerShare: CGFloat = 0.25
    /// The supplied first portrait, always below the chip.
    private let portrait: NSView
    /// An opaque AppKit view above the portrait.
    private let chip = NSView()
    /// The foreground stays above both the face and the chip.
    private let digits = NSTextField(labelWithString: "")

    /// The side of the portrait on the top-leading corner of `slot`.
    nonisolated package static func portraitSide(in slot: CGFloat) -> CGFloat {
        (slot * portraitShare).rounded()
    }

    /// The tabular digit size relative to the leading picture's slot.
    nonisolated package static func digitSize(in slot: CGFloat) -> CGFloat {
        (slot * 0.45).rounded()
    }

    /// A compact glyph sized to the row's existing portrait slot.
    package init(side: CGFloat, portrait: NSView, font: NSFont) {
        self.portrait = portrait
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        addSubview(portrait)
        chip.wantsLayer = true
        chip.layer?.cornerCurve = .continuous
        chip.setAccessibilityElement(false)
        addSubview(chip, positioned: .above, relativeTo: portrait)
        digits.alignment = .center
        digits.font = font
        digits.setAccessibilityElement(false)
        digits.cell?.setAccessibilityElement(false)
        addSubview(digits, positioned: .above, relativeTo: chip)
        setAccessibilityElement(false)
    }

    /// The supplied portrait and palette are composed by the caller.
    package required init?(coder: NSCoder) { nil }

    /// Places the portrait at the top leading corner.
    package override var isFlipped: Bool { true }

    /// The chip's physical frame and fill, including its overlap with the portrait.
    package var chipFrame: CGRect {
        let side = (bounds.width * Self.chipShare).rounded()
        return CGRect(x: bounds.maxX - side, y: bounds.maxY - side, width: side, height: side)
    }

    /// The ink as drawn in the current appearance.
    package var chipColour: CGColor? { chip.layer?.backgroundColor }

    /// The count's current text colour.
    package var digitsColour: NSColor? { digits.textColor }

    /// Rebinds the compact text without replacing the portrait.
    package func setCountText(_ text: String) {
        digits.stringValue = text
        needsLayout = true
    }

    /// Applies the unselected or selected palette without changing the surrounding row.
    package func setPalette(chip fill: NSColor, digits ink: NSColor) {
        chip.layer?.backgroundColor = fill.cgColor
        digits.textColor = ink
    }

    /// Centres the count cap height above the chip's opaque surface.
    package override func layout() {
        super.layout()
        portrait.frame.origin = .zero
        chip.frame = chipFrame
        chip.layer?.cornerRadius = (chipFrame.width * Self.cornerShare).rounded()
        digits.sizeToFit()
        guard let font = digits.font else { return }
        let capCentre = (digits.frame.height - font.ascender + font.descender) / 2 + font.ascender - font.capHeight / 2
        digits.frame.origin = CGPoint(x: chip.frame.midX - digits.frame.width / 2, y: (chip.frame.midY - capCentre).rounded())
    }
}
