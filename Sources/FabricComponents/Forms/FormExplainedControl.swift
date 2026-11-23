package import SwiftUI

/// An action or the status that replaces it, above persistent form guidance.
nonisolated package enum FormExplainedControlPlacement: Equatable, Sendable {
    /// The surrounding native action row already provides its lower inset.
    case action
    /// A progress line or result needs clearance before the explanatory text.
    case status

    /// The vertical distance after the supplied control.
    fileprivate var gap: CGFloat { self == .status ? 10 : 0 }
}

/// Places the explanation underneath a form action, progress or outcome.
package struct FormExplainedControl<Control: View, Explanation: View>: View {
    /// Determines the measured space below the control.
    private let placement: FormExplainedControlPlacement
    /// The supplied action or status line.
    private let control: Control
    /// The explanation that stays when the control changes state.
    private let explanation: Explanation

    /// Keeps guidance with the supplied control or status.
    package init(placement: FormExplainedControlPlacement, @ViewBuilder control: () -> Control, @ViewBuilder explanation: () -> Explanation) {
        self.placement = placement
        self.control = control()
        self.explanation = explanation()
    }

    /// The status and guidance share one leading edge.
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            control.padding(.bottom, placement.gap)
            explanation
        }
    }
}
