package import CoreGraphics

/// The transcript's text size: Messages' seven steps [M 45a] with the middle one as the default (DESIGN.md D36).
///
/// Settings > General > Text size and ⌘+ / ⌘− move it one step. It scales the transcript, the composer and the reply
/// overlay only (every token marked "× s" in DESIGN.md 2.2 and 2.3); the sidebar, the toolbar and the panels keep their
/// sizes. Each step is named by the body size it gives, so no step can be a number between two steps.
///
/// ```swift
/// let font = FabricFont.font(.bubbleBody, scale: .size16)     // 16 pt body
/// let larger = TranscriptScale.standard.larger                // .size16
/// ```
nonisolated package enum TranscriptScale: Int, CaseIterable, Sendable, Comparable {
    /// Body text at 10 pt.
    case size10
    /// Body text at 11 pt.
    case size11
    /// Body text at 12 pt.
    case size12
    /// Body text at 13 pt, Messages' default.
    case size13
    /// Body text at 16 pt.
    case size16
    /// Body text at 20 pt.
    case size20
    /// Body text at 26 pt (200 percent, WCAG 1.4.4).
    case size26

    /// The default step, the middle of the seven.
    package static let standard = TranscriptScale.size13

    /// The body text size of this step in points.
    package var bodyPointSize: CGFloat {
        switch self {
        case .size10: 10
        case .size11: 11
        case .size12: 12
        case .size13: 13
        case .size16: 16
        case .size20: 20
        case .size26: 26
        }
    }

    /// The factor `s` every "× s" token is multiplied by: the body size over the default body size.
    package var factor: CGFloat {
        bodyPointSize / TranscriptScale.standard.bodyPointSize
    }

    /// The next larger step (⌘+), or nothing at the largest.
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
