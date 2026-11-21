public import AppKit

/// A native push button whose AppKit bezel uses the placement's current colour role.
open class TintedPushButtonView: ActionButtonView {
    /// Resolves the tint in the current appearance.
    private var tint: (NSAppearance) -> NSColor

    /// Sizes the native button around its title and supplies its bezel tint.
    package init(title: String, size: NSControl.ControlSize, tint: @escaping (NSAppearance) -> NSColor) {
        self.tint = tint
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .push
        controlSize = size
        applyTint()
        sizeToFit()
    }

    /// Buttons are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Updates the role in place after display options change.
    package func refreshTint(_ tint: @escaping (NSAppearance) -> NSColor) {
        self.tint = tint
        applyTint()
    }

    /// Resolves the new appearance's variant of the role.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTint()
    }

    /// AppKit owns the rest, pressed and disabled bezel using this tint.
    private func applyTint() {
        bezelColor = tint(effectiveAppearance)
    }
}
