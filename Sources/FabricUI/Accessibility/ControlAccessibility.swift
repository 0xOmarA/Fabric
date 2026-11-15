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
/// retry.hideFromVoiceOver(because: .rowAction)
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
    /// otherwise still find. For a part that only repeats or decorates (a caption, a glyph, a label a row reads): a
    /// control or row hidden this way while it shows is unreachable to `AccessibilityAudit`; one hidden on purpose names
    /// why with `hideFromVoiceOver(because:)`.
    package func hideFromVoiceOver() {
        setVoiceOverElement(false)
    }

    /// Takes a control or row that shows out of what VoiceOver reads, for `reason`: the named allow-list of
    /// `AccessibilityAudit`'s reach rule (DESIGN.md 3.32.8), which reports every other control that shows and is not read.
    package func hideFromVoiceOver(because reason: VoiceOverStandIn) {
        setVoiceOverElement(false)
        HiddenOnPurpose.record(self, reason)
    }

    /// Takes the view and everything inside it out of what VoiceOver reads: the parts of a row whose own label reads
    /// them.
    package func hideTreeFromVoiceOver() {
        hideFromVoiceOver()
        subviews.forEach { $0.hideTreeFromVoiceOver() }
    }
}

/// Why a control or row that shows is out of what VoiceOver reads (DESIGN.md 3.32.8): the named allow-list of
/// `AccessibilityAudit`'s reach rule. A control hidden for none of these, as `hideFromVoiceOver()` hides a caption or a
/// glyph, is reported as unreachable while it shows, so a control hidden by mistake cannot pass the audit.
nonisolated package enum VoiceOverStandIn: String, Sendable, CaseIterable {
    /// A custom action of the row it sits in does what it does, by the same name (a failed message's Retry and Delete).
    case rowAction
    /// A table row that only separates others (a hairline): nothing selects it and it says nothing.
    case separator
    /// A loading placeholder (a search's skeleton cards) standing for rows still coming: nothing selects it and it has
    /// nothing to say; the result count announced once the rows arrive speaks for it (DESIGN.md 3.32.6).
    case loading
    /// A message drawn inside a card whose own element reads it, goes to it when pressed and carries its actions (a
    /// pinned message of the Pins tab, DESIGN.md 3.13.7).
    case readByItsCard
}

/// The views hidden from VoiceOver on purpose while they show (`hideFromVoiceOver(because:)`), each with why.
enum HiddenOnPurpose {
    /// The views, weakly, so a view leaves the list with itself, with the raw value of their reason.
    private static let hidden = NSMapTable<NSView, NSString>.weakToStrongObjects()

    /// Records that `view` was hidden for `reason`.
    static func record(_ view: NSView, _ reason: VoiceOverStandIn) {
        hidden.setObject(reason.rawValue as NSString, forKey: view)
    }

    /// Why `view`, or the nearest of its ancestors hidden on purpose, is out of what VoiceOver reads; nil when neither was
    /// hidden on purpose.
    static func reason(of view: NSView) -> VoiceOverStandIn? {
        let around = hidden.keyEnumerator().allObjects.compactMap { $0 as? NSView }.filter { view.isDescendant(of: $0) }
        // The nearest: the one inside every other.
        guard let nearest = around.first(where: { candidate in around.allSatisfy { candidate.isDescendant(of: $0) } }),
            let raw = hidden.object(forKey: nearest)
        else {
            return nil
        }
        return VoiceOverStandIn(rawValue: raw as String)
    }
}

/// Words VoiceOver reads for a control whose tooltip names its key (DESIGN.md 3.32.3: a symbol-only control's label is
/// its action, and its tooltip adds the key).
nonisolated package enum VoiceOverText {
    /// The modifier glyphs a key equivalent is written with.
    package static let modifierGlyphs: Set<Character> = ["⌘", "⌥", "⇧", "⌃"]

    /// The key names a key equivalent can end in after its modifiers, beside a single character ("⌘B", "⌥⌘K").
    package static let keyNames: Set<String> = ["Return", "Enter", "Delete", "Tab", "Space", "Esc", "Escape", "Home", "End", "↑", "↓", "←", "→"]

    /// `text` without the key equivalent at its end ("Bold ⌘B" reads "Bold", "Inline Code ⌥⌘K" reads "Inline Code").
    package static func withoutKeys(_ text: String) -> String {
        var words = text.split(separator: " ", omittingEmptySubsequences: false)
        while let last = words.last, last.contains(where: modifierGlyphs.contains) {
            words.removeLast()
        }
        return words.joined(separator: " ")
    }

    /// Whether `text` ends in a key equivalent as Fabric writes one: a last word of one or more modifier glyphs and then
    /// one character or a key's name ("Bold ⌘B", "Send ⇧Return"). A glyph inside the words ("press ⌘K to search", a
    /// conversation named "⇧ club") is not a key the control reads.
    package static func endsWithKey(_ text: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard let word = words.last else {
            return false
        }
        let key = String(word.drop { modifierGlyphs.contains($0) })
        guard key.count < word.count, let first = key.first else {
            return false
        }
        if key.count == 1 {
            return !modifierGlyphs.contains(first)
        }
        let function = first == "F" && key.count <= 3 && key.dropFirst().allSatisfy(\.isASCII) && key.dropFirst().allSatisfy(\.isNumber)
        return keyNames.contains(key) || function
    }
}
