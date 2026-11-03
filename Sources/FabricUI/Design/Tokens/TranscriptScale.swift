package import QuartzCore

/// The transcript's text size: seven steps with the 14 pt body in the middle (DESIGN.md 2.1, D36 revised for the
/// 14 pt body).
///
/// Settings > General > Text size and View > Bigger (⌘+), Smaller (⌘−) and Actual Size set it. It scales the message
/// rows of the conversation card, the right card, the Pins tab and the search preview, the composers, the inline
/// editor and the join and replacement bars (every role and token marked "× s" in 2.2 and 2.3); the rail, the list
/// pane, the toolbar, card headers, menus, sheets and forms keep their sizes. Each step is named by its body size, so
/// no step can lie between two.
///
/// ```swift
/// let font = FabricFont.font(.messageBody, scale: .size17)   // 17 pt body
/// let larger = TranscriptScale.standard.larger               // .size17
/// ```
nonisolated package enum TranscriptScale: Int, CaseIterable, Sendable, Comparable {
    /// Body text at 11 pt.
    case size11
    /// Body text at 12 pt.
    case size12
    /// Body text at 13 pt.
    case size13
    /// Body text at 14 pt, the default.
    case size14
    /// Body text at 17 pt.
    case size17
    /// Body text at 21 pt.
    case size21
    /// Body text at 28 pt: 200 percent, WCAG 1.4.4.
    case size28

    /// The default step, the fourth of seven.
    package static let standard = TranscriptScale.size14

    /// The body text size of this step in points.
    package var bodyPointSize: CGFloat {
        switch self {
        case .size11: 11
        case .size12: 12
        case .size13: 13
        case .size14: 14
        case .size17: 17
        case .size21: 21
        case .size28: 28
        }
    }

    /// The factor every "× s" token is multiplied by: the body size over 14 (0.79 to exactly 2.0).
    package var factor: CGFloat {
        bodyPointSize / TranscriptScale.standard.bodyPointSize
    }

    /// The next larger step (⌘+), or nothing at the largest, where ⌘+ stops.
    package var larger: TranscriptScale? {
        TranscriptScale(rawValue: rawValue &+ 1)
    }

    /// The next smaller step (⌘−), or nothing at the smallest.
    package var smaller: TranscriptScale? {
        TranscriptScale(rawValue: rawValue &- 1)
    }

    /// Orders the steps from the smallest text to the largest.
    package static func < (lhs: TranscriptScale, rhs: TranscriptScale) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
