package import AppKit

/// The completion row's full-width transient plate stays separate from its keyboard selection.
package final class ComposerCompletionPlate: NSView {
    /// Whether the current pointer state supplies a plate.
    private var hasPlate = false

    /// The passive plate sits below the native row contents.
    package init() {
        super.init(frame: .zero)
        wantsLayer = true
        alphaValue = 0
    }

    /// Completion rows assemble their plates in code.
    package required init?(coder: NSCoder) { nil }

    /// The candidate's whole bounds remain its hit target.
    override package func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Highlights hover or press under an unselected option. A departing pointer fades out immediately.
    package func show(_ state: InteractionState, ink: NSColor, duration: TimeInterval) {
        let visible = state.plate == .hovered || state.plate == .pressed
        if visible {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                InteractionTreatmentLayer.placeFace(on: layer, geometry: InteractionGeometry(radius: 0, continuous: false), fill: ink)
            }
        }
        guard hasPlate != visible else { return }
        hasPlate = visible
        if visible || duration <= 0 {
            alphaValue = visible ? 1 : 0
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = .init(name: .easeOut)
                animator().alphaValue = 0
            }
        }
    }
}
