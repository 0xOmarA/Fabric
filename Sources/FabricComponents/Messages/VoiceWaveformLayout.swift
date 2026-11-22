package import CoreGraphics

/// The bars of a voice message's waveform in its transcript card (C-417, as Slack draws an audio clip): the levels the
/// sender's client measured, scaled to 0...1, spread over the width the card leaves beside the duration. Each bar takes
/// the loudest level of its stretch, so a short clip and a long one both fill the same width. A clip sent without a
/// waveform draws flat bars, so the card still reads as a voice message.
///
/// ```swift
/// let bars = VoiceWaveformLayout.bars([0.1, 0.8, 0.4], in: CGRect(x: 62, y: 38, width: 200, height: 16))
/// ```
nonisolated package enum VoiceWaveformLayout {
    /// The bars of `levels` across `frame`, each centred on the frame's middle line.
    package static func bars(_ levels: [Double], in frame: CGRect) -> [CGRect] {
        let metrics = VoiceWaveformMetrics.self
        let pitch = metrics.barWidth + metrics.barGap
        let count = Int(((frame.width + metrics.barGap) / pitch).rounded(.down))
        guard count > 0, frame.height > 0 else {
            return []
        }
        let tallest = min(metrics.maximumHeight, frame.height)
        let shortest = min(metrics.minimumHeight, tallest)
        return (0..<count).map { index in
            let level = loudest(levels, bar: index, of: count)
            let height = (shortest + (tallest - shortest) * level).rounded()
            return CGRect(x: frame.minX + CGFloat(index) * pitch, y: (frame.midY - height / 2).rounded(), width: metrics.barWidth, height: height)
        }
    }

    /// The loudest level in bar `index`'s stretch of `levels`, clamped to 0...1; 0 without levels.
    private static func loudest(_ levels: [Double], bar index: Int, of count: Int) -> CGFloat {
        guard !levels.isEmpty else {
            return 0
        }
        let start = index * levels.count / count
        let end = max(start + 1, (index + 1) * levels.count / count)
        let level = levels[start..<min(end, levels.count)].max() ?? 0
        return CGFloat(min(max(level, 0), 1))
    }
}
