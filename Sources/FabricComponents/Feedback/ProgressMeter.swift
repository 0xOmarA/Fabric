package import SwiftUI

/// The measured shape of a progress meter.
nonisolated package enum ProgressMeterMetrics {
    /// The bar's thickness in a list row.
    package static let rowHeight: CGFloat = 4
    /// The bar's thickness under a page's overall line.
    package static let pageHeight: CGFloat = 6
}

/// A horizontal bar that fills from its leading edge with a share from 0 to 1, over a track. Without a share (the end
/// is not known yet) it draws the track alone, and the caller's words say what is happening. Assistive applications
/// read it as a progress indicator with its percentage.
///
/// ```swift
/// ProgressMeter(fraction: 0.43, track: track, fill: accent, label: "Design reviews")
/// ```
package struct ProgressMeter: View {
    /// The share filled, or nil when it is not known.
    private let fraction: Double?
    /// The thickness.
    private let height: CGFloat
    /// The unfilled track's colour.
    private let track: Color
    /// The fill's colour.
    private let fill: Color
    /// What the bar measures, for assistive applications.
    private let label: String

    /// A meter of `fraction` (clamped to 0 through 1), `height` thick.
    package init(fraction: Double?, height: CGFloat = ProgressMeterMetrics.rowHeight, track: Color, fill: Color, label: String) {
        self.fraction = fraction.map { min(max($0, 0), 1) }
        self.height = height
        self.track = track
        self.fill = fill
        self.label = label
    }

    /// The track with the fill over its leading part, both fully rounded.
    package var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous).fill(track)
                if let fraction, fraction > 0 {
                    Capsule(style: .continuous).fill(fill)
                        .frame(width: max(proxy.size.width * fraction, height))
                }
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(fraction.map { "\(Int(($0 * 100).rounded(.down)))%" } ?? "")
        .accessibilityAddTraits(.updatesFrequently)
    }
}
