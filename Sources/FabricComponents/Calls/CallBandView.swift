package import AppKit

/// One of the call window's two bands, Slack's huddle window chrome (`huddles/013`): a horizontal gradient between
/// `callBandLight` and `callBandDark`, the title band light at its leading end and the control band dark there. A band
/// takes no clicks, so the window moves by it.
package final class CallBandView: NSView {
    /// Which end of the band is light.
    package enum Shade {
        /// Light at the leading end: the title band.
        case lightLeading
        /// Dark at the leading end: the control band.
        case darkLeading
    }

    /// The band's shade.
    let shade: Shade
    /// The gradient.
    private let gradient = CAGradientLayer()

    /// Resolves the two colour roles of this band.
    private let colours: @MainActor (NSAppearance) -> (light: NSColor, dark: NSColor)

    /// A band of `shade` with colours resolved by its host's appearance.
    package init(shade: Shade, colours: @escaping @MainActor (NSAppearance) -> (NSColor, NSColor)) {
        self.colours = colours
        self.shade = shade
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(gradient)
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        setAccessibilityElement(false)
        paint()
    }

    /// Bands are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The gradient fills the band.
    override package func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    /// Resolves the colours in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The gradient's colours, leading to trailing.
    private func paint() {
        let pair = colours(effectiveAppearance)
        let light = pair.light.cgColor
        let dark = pair.dark.cgColor
        gradient.colors = shade == .lightLeading ? [light, dark] : [dark, light]
    }

    /// The band takes no clicks.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
