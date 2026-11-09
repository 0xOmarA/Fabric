package import AppKit

/// A group direct conversation's leading glyph on a compact row, Slack's group DM mark (shell/020): the first other
/// member's 14 pt avatar at the top leading corner of the 20 pt slot, and over its bottom trailing corner a 13 pt rounded
/// chip holding the number of other members, "9+" above nine: dark digits on a white chip in light (shell/020), white
/// digits on a chip of the pane's own colour in dark (sidebar/036, 056).
package final class GroupGlyphView: NSView {
    /// The first other member's avatar.
    package let avatar: AvatarView
    /// The chip under the digits.
    private let chip = CALayer()
    /// The digits.
    private let digits = NSTextField(labelWithString: "")
    /// The number shown.
    package private(set) var count: Int
    /// The slot's side.
    package let side: CGFloat

    /// A glyph of `side` (the row's avatar size) showing `count` other members.
    package init(count: Int, side: CGFloat) {
        self.count = count
        self.side = side
        avatar = AvatarView(side: (side * Self.avatarShare).rounded(), surface: .listPane)
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        addSubview(avatar)
        chip.cornerCurve = .continuous
        layer?.addSublayer(chip)
        digits.alignment = .center
        digits.setAccessibilityElement(false)
        addSubview(digits)
        setAccessibilityElement(false)
        update(count: count)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The avatar's share of the slot (14 of 20).
    static let avatarShare: CGFloat = 0.7
    /// The chip's share of the slot (13 of 20).
    static let chipShare: CGFloat = 0.65

    /// The chip's frame (tests read it back).
    package var chipFrame: CGRect {
        let chipSide = (side * Self.chipShare).rounded()
        return CGRect(x: side - chipSide, y: side - chipSide, width: chipSide, height: chipSide)
    }

    /// Shows a new count.
    package func update(count: Int) {
        self.count = count
        digits.stringValue = CountTileView.text(for: count)
        needsLayout = true
    }

    /// Places the avatar, the chip and the digits.
    override package func layout() {
        super.layout()
        avatar.frame.origin = .zero
        let frame = chipFrame
        chip.frame = frame
        chip.cornerRadius = (frame.width * 0.25).rounded()
        let font = FabricFont.font(size: (side * 0.45).rounded(), weight: .semibold, design: .monospacedDigits)
        digits.font = font
        digits.sizeToFit()
        // The digits' cap height centred on the chip, not the label's line box, whose descent would sink them.
        let capCentre = (digits.frame.height - font.ascender + font.descender) / 2 + font.ascender - font.capHeight / 2
        digits.frame.origin = CGPoint(x: frame.midX - digits.frame.width / 2, y: (frame.midY - capCentre).rounded())
        applyColours()
    }

    /// Re-resolves colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The chip's and the digits' roles in `appearance`, as Slack's: in light a white chip under dark digits
    /// (shell/020); in dark the chip takes the pane's own colour and the digits the unread white (sidebar/036, 056).
    package static func roles(in appearance: DesignAppearance) -> (chip: ThemeColourRole, digits: ThemeColourRole) {
        appearance.isDark ? (.listWashOpaque, .listTextUnread) : (.listTextUnread, .listCountText)
    }

    /// The chip's colour as drawn (tests read it back).
    package var chipColour: CGColor? {
        chip.backgroundColor
    }

    /// The digits' colour as drawn (tests read it back).
    package var digitsColour: NSColor? {
        digits.textColor
    }

    /// Paints the chip and the digits in the appearance's roles.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: .standard)
        let roles = Self.roles(in: appearance)
        chip.backgroundColor = FabricColor.resolved(roles.chip, in: appearance).color.cgColor
        digits.textColor = FabricColor.resolved(roles.digits, in: appearance).color
    }
}
