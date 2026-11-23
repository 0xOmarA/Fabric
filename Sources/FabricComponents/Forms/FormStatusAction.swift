package import SwiftUI

/// The measured placement for a form status and the action it describes.
nonisolated package enum FormStatusActionPlacement: Equatable, Sendable {
    /// An explanatory line over its own action, as in a settings description.
    case below
    /// A compact action at the trailing edge when the current measure allows it.
    case trailingWhenFits
}

/// Keeps one status and its optional action in reading order as the form's measure changes.
package struct FormStatusAction<Status: View, Action: View>: View {
    /// The gap between a sentence and its action in C69.
    package static var gap: CGFloat { 12 }

    /// The Settings pane's chosen layout for this action.
    private let placement: FormStatusActionPlacement
    /// The current status message.
    private let status: Status
    /// The action for that message, if available.
    private let action: Action?

    /// Pairs a supplied status with a reachable native or SwiftUI action.
    package init(placement: FormStatusActionPlacement = .below, action: Action?, @ViewBuilder status: () -> Status) {
        self.placement = placement
        self.action = action
        self.status = status()
    }

    /// A translated or larger line can wrap and move its action under the same reading label.
    package var body: some View {
        if let action, placement == .trailingWhenFits {
            InlineStatusActionLayout(gap: Self.gap) {
                VStack(alignment: .leading, spacing: 0) { status }
                VStack(alignment: .leading, spacing: 0) { action }.fixedSize()
            }
        } else {
            VStack(alignment: .leading, spacing: Self.gap) {
                status
                if let action { action }
            }
        }
    }
}

/// Fits the same native action and label in both arrangements, so a resize keeps its control and first responder.
private struct InlineStatusActionLayout: Layout {
    /// The gap in both the inline and stacked arrangements.
    let gap: CGFloat

    /// The row and its two children after measuring the current proposal.
    private struct Frames {
        /// The occupied row.
        let size: CGSize
        /// The visible label.
        let status: CGRect
        /// Its available action.
        let action: CGRect
    }

    /// Fits a single line with the action if both ideal widths have room.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        frames(width: proposal.width, in: subviews).size
    }

    /// Places each child once in the layout's coordinates, which SwiftUI mirrors with reading direction.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        let positions = frames(width: bounds.width, in: subviews)
        for (view, frame) in zip(subviews, [positions.status, positions.action]) {
            let origin = CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY)
            view.place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    /// Keeps the action at its natural width. When the row is narrow only the sentence wraps.
    private func frames(width proposed: CGFloat?, in subviews: Subviews) -> Frames {
        let status = subviews[0]
        let action = subviews[1].sizeThatFits(.unspecified)
        let unwrapped = status.sizeThatFits(.unspecified)
        let natural = unwrapped.width + gap + action.width
        let available = proposed.flatMap { $0.isFinite ? $0 : nil } ?? natural
        if available >= natural {
            let height = max(unwrapped.height, action.height)
            return Frames(size: CGSize(width: available, height: height),
                          status: CGRect(origin: CGPoint(x: 0, y: (height - unwrapped.height) / 2), size: unwrapped),
                          action: CGRect(origin: CGPoint(x: available - action.width, y: (height - action.height) / 2), size: action))
        }
        let width = max(available, action.width)
        let wrapped = status.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return Frames(size: CGSize(width: width, height: wrapped.height + gap + action.height),
                      status: CGRect(origin: .zero, size: wrapped),
                      action: CGRect(origin: CGPoint(x: 0, y: wrapped.height + gap), size: action))
    }
}
