package import AppKit
package import FabricComponents
package import SwiftUI

/// Slack's spinner (`search/030`, `search/031`, `states/039`): an open arc, three fifths of a turn with round caps, in
/// `spinnerArc` (Slack's #1D9BD1 blue), on no track, turning once every 0.8 s. Fabric draws it; no form shows the
/// system's `NSProgressIndicator` or `ProgressView` spinner. The arc is a shape layer whose resting angle is fixed and
/// turns only through a Core Animation animation, which a render (the layer's model values) never draws, so an
/// offscreen render always draws the same frame; it stands still under Reduce Motion. It is
/// hidden from VoiceOver: the words beside it ("Working…") say what runs.
///
/// ```swift
/// let spinner = SlackSpinnerView(side: SlackSpinnerView.side)
/// ```
package final class SlackSpinnerView: ProgressArcView {
    /// The display options' contrast from the current AppKit or SwiftUI host.
    package var contrast: ContrastSetting = .standard {
        didSet { ink = Self.arcInk(contrast) }
    }

    /// The stroke layer used by the existing surface tests.
    package var arc: CAShapeLayer { shapeLayer }

    /// The rotation key shared by the two platform hosts.
    package static let turnKey = ProgressArcView.animationKey

    /// Whether motion permits the indicator to rotate.
    package var turns: Bool {
        get { animates }
        set { animates = newValue }
    }

    /// Uses the shared arc while the containing surface resolves appearance and reduced motion.
    package init(side: CGFloat = ProgressArcView.side) {
        super.init(side: side, animates: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, ink: Self.arcInk(.standard))
    }

    /// Progress is created from its measured role.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The compact work indicator's ink for the current appearance.
    private static func arcInk(_ contrast: ContrastSetting) -> (NSAppearance) -> NSColor {
        { native in FabricColor.resolved(.spinnerArc, in: DesignAppearance(native, contrast: contrast)).color }
    }
}

/// Slack's spinner in SwiftUI (`SlackSpinnerView`), `side` points across, in the environment's contrast.
package struct SlackSpinner: NSViewRepresentable {
    /// The side.
    let side: CGFloat
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// Whether Reduce Motion is on.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A spinner `side` points across.
    package init(side: CGFloat = SlackSpinnerView.side) {
        self.side = side
    }

    /// The spinner.
    package func makeNSView(context: Context) -> SlackSpinnerView {
        SlackSpinnerView(side: side)
    }

    /// Follows the contrast and Reduce Motion.
    package func updateNSView(_ view: SlackSpinnerView, context: Context) {
        view.contrast = contrast
        view.turns = !reduceMotion
    }

    /// The side.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: SlackSpinnerView, context: Context) -> CGSize? {
        CGSize(width: side, height: side)
    }
}
