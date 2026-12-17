package import AppKit

/// How a label, a role, a value or a hiding reaches VoiceOver on an AppKit control (DESIGN.md 3.32.3 and 3.32.8,
/// ES 1.8.9).
///
/// AppKit makes a control's cell the accessibility element an assistive application reads, and leaves the control
/// itself out of the tree. A label set on the control stays on the control: VoiceOver then reads the cell's own label,
/// which for a symbol-only button is the symbol's built-in description ("go down", "favorite") or nothing; a role set on
/// the control leaves the cell reading "button"; and a control set not to be an element keeps its cell in the tree. So a
/// control is named, given a role, a value or help, and hidden through these, which write the cell as well as the
/// control (the control too, so code and the design sidecar that read the control see the same words). Lint L44 refuses
/// `setAccessibilityLabel`, `setAccessibilityRole` and `setAccessibilityElement(false)` called on a control directly.
///
/// ```swift
/// more.setVoiceOverLabel(L10n.headerMore())
/// chevronGlyph.hideFromVoiceOver()
/// ```
extension NSControl {
    /// Names the control for VoiceOver: `label` on its cell, the element VoiceOver reads, and on the control.
    package func setVoiceOverLabel(_ label: String?) {
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
    }

    /// Gives the control `role` for VoiceOver, on its cell and on the control.
    package func setVoiceOverRole(_ role: NSAccessibility.Role?) {
        setAccessibilityRole(role)
        cell?.setAccessibilityRole(role)
    }

    /// Gives the control `value` for VoiceOver (a radio button's selection), on its cell and on the control.
    package func setVoiceOverValue(_ value: Any?) {
        setAccessibilityValue(value)
        cell?.setAccessibilityValue(value)
    }

    /// Gives the control `help`, which VoiceOver reads after its label and role: what the label leaves to the context
    /// ("Message Alice Liddell" for a button titled "Message", whose label stays its title so Voice Control finds it).
    package func setVoiceOverHelp(_ help: String?) {
        setAccessibilityHelp(help)
        cell?.setAccessibilityHelp(help)
    }
}

/// Whether VoiceOver reads a view, through the cell for a control.
extension NSView {
    /// Whether VoiceOver reads the view: for a control, whether its cell is an element, since the cell is what
    /// VoiceOver reads of it; for any other view, the view's own flag. A view's subviews stay reachable either way
    /// unless they are hidden in turn.
    package func setVoiceOverElement(_ isElement: Bool) {
        setAccessibilityElement(isElement)
        (self as? NSControl)?.cell?.setAccessibilityElement(isElement)
    }

    /// Takes the view out of what VoiceOver reads; for a control, its cell too, which is the element VoiceOver would
    /// otherwise still find. Use this for decorative parts or actions read through their row.
    package func hideFromVoiceOver() {
        setVoiceOverElement(false)
    }

    /// Takes the view and everything inside it out of what VoiceOver reads: the parts of a row whose own label reads
    /// them.
    package func hideTreeFromVoiceOver() {
        hideFromVoiceOver()
        subviews.forEach { $0.hideTreeFromVoiceOver() }
    }
}

/// Words VoiceOver reads for a control whose tooltip names its key (DESIGN.md 3.32.3: a symbol-only control's label is
/// its action, and its tooltip adds the key).
nonisolated package enum VoiceOverText {
    /// The modifier glyphs a key equivalent is written with.
    private static let modifierGlyphs: Set<Character> = ["⌘", "⌥", "⇧", "⌃"]

    /// `text` without the key equivalent at its end ("Bold ⌘B" reads "Bold", "Inline Code ⌥⌘K" reads "Inline Code").
    package static func withoutKeys(_ text: String) -> String {
        var words = text.split(separator: " ", omittingEmptySubsequences: false)
        while let last = words.last, last.contains(where: modifierGlyphs.contains) {
            words.removeLast()
        }
        return words.joined(separator: " ")
    }
}
