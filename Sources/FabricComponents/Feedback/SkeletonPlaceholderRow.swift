package import AppKit

/// A static picture and two bars that hold the place of an incoming room or search result.
package final class SkeletonPlaceholderRow: NSView {
    /// The measure of the content expected at this position.
    nonisolated package enum Placement: CaseIterable, Sendable {
        /// Public directory rooms and the conversations in a space.
        case directoryRoom
        /// A search result, whose backing matches the loaded result card.
        case searchResult

        /// The height reserved before the content arrives.
        package var height: CGFloat { self == .directoryRoom ? 64 : 72 }

        /// The corner treatment used by the corresponding content.
        fileprivate var cornerCurve: CALayerCornerCurve { self == .directoryRoom ? .continuous : .circular }

        /// The width the two bars may occupy after the picture and insets.
        private var barsX: CGFloat { self == .directoryRoom ? 64 : 54 }

        /// Measures only the bars again when the column's width changes.
        @MainActor fileprivate func shapes(at width: CGFloat) -> [SkeletonPlaceholderShape] {
            let available = max(0, width - barsX - 16)
            let picture = self == .directoryRoom ? (side: 36.0, radius: 8.0) : (side: 28.0, radius: 6.0)
            let pictureShape = SkeletonPlaceholderShape(
                frame: CGRect(x: 16, y: 14, width: picture.side, height: picture.side), radius: picture.radius)
            let first = self == .directoryRoom ? (top: 20.0, width: available * 0.4) : (top: 18.0, width: min(210, available))
            let secondWidth = self == .directoryRoom ? available * 0.7 : min(420, available)
            return [
                pictureShape,
                SkeletonPlaceholderShape(frame: CGRect(x: barsX, y: first.top, width: first.width, height: 8), radius: 4),
                SkeletonPlaceholderShape(frame: CGRect(x: barsX, y: 36, width: secondWidth, height: 8), radius: 4),
            ]
        }
    }

    /// The shapes and inks of this placement.
    private let placement: Placement
    /// Search uses its result backing; directory rows sit on their list backing.
    private let plate: NSView?
    /// The shared appearance-aware placeholder drawing.
    private let placeholder: SkeletonPlaceholderView

    /// Makes a decorative loading row. The containing list announces the read.
    package init(_ placement: Placement, plate: NSView? = nil, ink: @escaping (NSAppearance) -> NSColor) {
        self.placement = placement
        self.plate = plate
        placeholder = SkeletonPlaceholderView(shapes: [], fade: .none, label: "", frame: .zero, ink: ink)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        if placement == .directoryRoom {
            heightAnchor.constraint(equalToConstant: placement.height).isActive = true
        }
        if let plate {
            addSubview(plate)
        }
        addSubview(placeholder)
        placeholder.setAccessibilityElement(false)
        setAccessibilityElement(false)
    }

    /// Rows are created for the current read.
    required init?(coder: NSCoder) { nil }

    /// Measures in the same top-left coordinates as the incoming content.
    override package var isFlipped: Bool { true }

    /// Keeps the existing layers when results resize or the window moves between appearances.
    override package func layout() {
        super.layout()
        plate?.frame = bounds
        placeholder.frame = bounds
        placeholder.show(placement.shapes(at: bounds.width), fade: .none, cornerCurve: placement.cornerCurve)
    }
}
