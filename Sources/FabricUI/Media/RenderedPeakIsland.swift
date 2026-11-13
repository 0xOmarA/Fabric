internal import AVKit

/// The unsafe island of the media playback check (BB 1.6): reading the samples an offline `AVAudioEngine` rendered.
///
/// `AVAudioPCMBuffer` hands its samples out only by pointer before macOS 27 (`floatChannelData`, one pointer per
/// channel buffer), which strict memory safety marks unsafe; the span accessors of macOS 27 are marked unsafe on the
/// mutable buffer too. The check reads the buffer right after `renderOffline` filled it and keeps no pointer.
///
/// ```swift
/// guard let loudest = RenderedPeakIsland.peak(of: buffer) else { return .refused("...") }
/// ```
///
/// Safety: the channel pointers are read only inside `peak(of:)`, while its caller holds the buffer, and never past the
/// `frameLength` × `stride` samples `renderOffline` filled.
nonisolated enum RenderedPeakIsland {
    /// The magnitude of the loudest of the `frameLength` frames in `buffer`, every channel read; absent when the buffer
    /// holds no 32-bit float samples.
    static func peak(of buffer: AVAudioPCMBuffer) -> Float? {
        guard let channels = unsafe buffer.floatChannelData else {
            return nil
        }
        let buffers = buffer.format.isInterleaved ? 1 : Int(buffer.format.channelCount)
        let samples = Int(buffer.frameLength) * buffer.stride
        var peak: Float = 0
        for index in 0..<buffers {
            let channel = unsafe UnsafeBufferPointer(start: channels[index], count: samples)
            for unsafe sample in unsafe channel {
                peak = max(peak, abs(sample))
            }
        }
        return peak
    }
}
