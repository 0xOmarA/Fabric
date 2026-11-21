public import AppKit

/// The 2 pt `focusRing` ring a directory row, the server chip or a space browser group header shows while it holds
/// keyboard focus (DESIGN.md 3.16.6), drawn by its layer; it takes no clicks and VoiceOver does not read it.
open class FormFocusOutlineView: NSView {
    /// The measured stroke on the directory rows and filter chip.
    private static let lineWidth: CGFloat = 2
    /// Supplies the outline role in the current appearance.
    private let ink: (NSAppearance) -> NSColor

    /// A hidden ring with corners of `radius`.
    package init(radius: CGFloat, ink: @escaping (NSAppearance) -> NSColor) {
        self.ink = ink
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = Self.lineWidth
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        isHidden = true
        applyColour()
    }

    /// Rings are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Re-resolves the colour.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColour()
    }

    /// Never takes the pointer.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Decoration, not an element.
    override public func isAccessibilityElement() -> Bool {
        false
    }

    /// `focusRing` in the current appearance.
    private func applyColour() {
        layer?.borderColor = ink(effectiveAppearance).cgColor
    }
}
