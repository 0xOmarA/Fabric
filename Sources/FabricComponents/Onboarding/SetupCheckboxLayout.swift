package import AppKit

/// The sign-in checkbox title and mark sit on a single measured line (DESIGN 3.22.8).
@MainActor
package enum SetupCheckboxLayout {
    /// The space between the mark and its title.
    package static let titleGap: CGFloat = 12
    /// The disabled control's retained ink.
    package static let disabledAlpha: CGFloat = 0.45

    /// Aligns the cap height and baseline in the row's allotted space.
    package static func baseline(font: NSFont, height: CGFloat) -> CGFloat {
        ((height - (font.ascender - font.descender)) / 2 + font.ascender).rounded()
    }

    /// Centres the mark on the title's capital letters.
    package static func mark(font: NSFont, rowHeight: CGFloat) -> CGRect {
        let capCentre = baseline(font: font, height: rowHeight) - font.capHeight / 2
        let side = ChoiceMarkVariant.setup.side
        return CGRect(x: 0, y: (capCentre - side / 2).rounded(), width: side, height: side)
    }

    /// Draws the title from the same baseline used to place the checkbox and focus ring.
    package static func draw(_ title: NSAttributedString, font: NSFont, height: CGFloat) {
        let x = ChoiceMarkVariant.setup.side + titleGap
        title.draw(at: CGPoint(x: x, y: baseline(font: font, height: height) - font.ascender))
    }
}
