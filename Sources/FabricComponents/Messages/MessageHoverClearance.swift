package import AppKit

/// Keeps the C51 action strip and its compact More control clear of neighboring message ink.
nonisolated package enum MessageHoverClearance {
    /// The presentation chosen together with its complete hit frame.
    package struct Placement: Equatable {
        /// The measured frame of the native bar.
        package let frame: CGRect
        /// Whether the bar presents More on its own.
        package let compact: Bool
    }

    /// Finds the closest lane with `textGap` to the supplied ink, using a compact bar when the full strip cannot fit.
    package static func place(
        preferred: CGRect, compactWidth: CGFloat, viewport: CGRect, ink: [CGRect], textGap: CGFloat, rightToLeft: Bool = false
    ) -> Placement? {
        guard !viewport.isEmpty, preferred.height <= viewport.height else { return nil }
        let protected = ink.filter { !$0.isEmpty }.map { $0.insetBy(dx: -textGap, dy: -textGap) }
        if let full = lane(width: preferred.width, y: preferred.minY, preferred: preferred, viewport: viewport, protected: protected, rightToLeft: rightToLeft) {
            return Placement(frame: full, compact: false)
        }
        let bottom = viewport.maxY - preferred.height
        let top = viewport.minY
        let proposed = preferred.minY
        let candidates = [proposed] + protected.flatMap { [$0.minY - preferred.height, $0.maxY] }
        let nearby = Set(candidates.map { min(max($0, top), bottom) }).sorted {
            (abs($0 - proposed), $0) < (abs($1 - proposed), $1)
        }
        for y in nearby where abs(y - proposed) <= preferred.height {
            if let compact = lane(width: compactWidth, y: y, preferred: preferred, viewport: viewport, protected: protected, rightToLeft: rightToLeft) {
                return Placement(frame: compact, compact: true)
            }
        }
        return nil
    }

    /// Chooses the clear x at this height closest to the preferred trailing or mirrored leading edge.
    private static func lane(width: CGFloat, y: CGFloat, preferred: CGRect, viewport: CGRect, protected: [CGRect], rightToLeft: Bool) -> CGRect? {
        guard width <= viewport.width else { return nil }
        let leading = viewport.minX
        let trailing = viewport.maxX - width
        let logicalEdge = rightToLeft ? preferred.minX : preferred.maxX - width
        let active = protected.filter { $0.maxY > y && $0.minY < y + preferred.height }
        let points = [logicalEdge, leading, trailing] + active.flatMap { [$0.minX - width, $0.maxX] }
        let choices = points.map { min(max($0, leading), trailing) }
        let clear = choices.filter { x in active.allSatisfy { x + width <= $0.minX || x >= $0.maxX } }
        guard let x = clear.min(by: { abs($0 - logicalEdge) < abs($1 - logicalEdge) }) else { return nil }
        return CGRect(x: x, y: y, width: width, height: preferred.height)
    }
}
