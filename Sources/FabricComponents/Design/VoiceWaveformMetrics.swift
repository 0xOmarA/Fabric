package import CoreGraphics

/// The measures of a voice message's waveform in its transcript card (C-417).
nonisolated package enum VoiceWaveformMetrics {
    /// One bar's width.
    package static let barWidth: CGFloat = 2
    /// The space between two bars.
    package static let barGap: CGFloat = 2
    /// A silent stretch's bar, still visible.
    package static let minimumHeight: CGFloat = 2
    /// The loudest stretch's bar.
    package static let maximumHeight: CGFloat = 16
    /// A bar's corner radius, half its width.
    package static let barRadius: CGFloat = 1
    /// The space between the waveform and the duration after it.
    package static let durationGap: CGFloat = 8
}
