package import FabricJSON

/// What makes an `m.audio` event a voice message (C-417): the `org.matrix.msc3245.voice` marker its sender's client
/// adds to a recording, and the waveform it measured (`org.matrix.msc1767.audio`), scaled to 0...1. An audio file sent
/// as a file has no marker and is no voice clip. The values are untrusted: a mistyped or out-of-range level is dropped
/// and at most `maximumLevels` are read.
///
/// ```swift
/// let clip = VoiceClip.of(content.extensions)   // nil for an uploaded .m4a
/// ```
nonisolated package struct VoiceClip: Sendable, Hashable {
    /// The most waveform levels read from one event; MSC1767 asks senders for far fewer.
    package static let maximumLevels = 1_024
    /// The top of MSC1767's level scale.
    private static let fullScale = 1_024.0

    /// The waveform, oldest sample first, each level in 0...1; empty when the sender sent none.
    package let waveform: [Double]

    /// A voice clip with `waveform`.
    package init(waveform: [Double]) {
        self.waveform = waveform
    }

    /// The voice clip `extensions` describe, or `nil` without the voice marker.
    package static func of(_ extensions: JSONObject) -> VoiceClip? {
        guard extensions["org.matrix.msc3245.voice"] != nil else {
            return nil
        }
        guard case .object(let audio)? = extensions["org.matrix.msc1767.audio"], case .array(let values)? = audio["waveform"] else {
            return VoiceClip(waveform: [])
        }
        let levels = values.prefix(maximumLevels).compactMap { value -> Double? in
            guard case .number(let number) = value else {
                return nil
            }
            let level = number.double()
            return level.isFinite ? min(max(level / fullScale, 0), 1) : nil
        }
        return VoiceClip(waveform: levels)
    }
}
