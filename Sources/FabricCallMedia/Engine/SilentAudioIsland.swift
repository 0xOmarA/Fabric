internal import FabricWebRTCAudio
internal import Foundation

/// The unsafe island of the silent audio device (BB 1.6): handing WebRTC's audio device module the buffers a speaker's
/// render callback and a microphone's capture callback would hand it.
///
/// WebRTC's `getPlayoutData` and `deliverRecordedData` blocks take the Core Audio callback's arguments, an
/// `AudioBufferList` over raw sample memory, render flags and a time stamp, all by pointer, which strict memory safety
/// marks unsafe; nothing else of `SilentAudioDevice` is. The buffers are 16-bit mono PCM, one buffer of `frames`
/// samples, as the module expects of a device whose `outputNumberOfChannels` and `inputNumberOfChannels` are 1.
///
/// ```swift
/// let loudest = SilentAudioIsland.pull(480, from: delegate, at: sampleTime)
/// SilentAudioIsland.deliver(tone, to: delegate, at: sampleTime)
/// ```
///
/// Safety: the `AudioBufferList` points into a Swift array that `withUnsafeMutableBytes` holds for the length of the
/// block call and states that array's byte count, and the flags and time stamp are locals that outlive the call.
enum SilentAudioIsland {
    /// Pulls `frames` samples of the mixed received audio from WebRTC into a buffer that goes nowhere and returns the
    /// magnitude of the loudest of them; a pull WebRTC refuses counts as silence.
    static func pull(_ frames: Int, from delegate: any RTCAudioDeviceDelegate, at sampleTime: Int64) -> Int {
        var samples = [Int16](repeating: 0, count: frames)
        var flags = AudioUnitRenderActionFlags()
        var timestamp = Self.timestamp(at: sampleTime)
        let status = samples.withUnsafeMutableBytes { bytes in
            var list = unsafe AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            return unsafe delegate.getPlayoutData(&flags, &timestamp, 0, UInt32(frames), &list)
        }
        guard status == noErr else {
            return 0
        }
        return samples.reduce(0) { max($0, abs(Int($1))) }
    }

    /// Delivers `samples` to WebRTC as recorded audio.
    static func deliver(_ samples: [Int16], to delegate: any RTCAudioDeviceDelegate, at sampleTime: Int64) {
        var recorded = samples
        var flags = AudioUnitRenderActionFlags()
        var timestamp = Self.timestamp(at: sampleTime)
        let frames = UInt32(recorded.count)
        _ = recorded.withUnsafeMutableBytes { bytes in
            var list = unsafe AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            return unsafe delegate.deliverRecordedData(&flags, &timestamp, 1, frames, &list, nil, nil)
        }
    }

    /// A time stamp carrying only the sample time.
    private static func timestamp(at sampleTime: Int64) -> AudioTimeStamp {
        var timestamp = AudioTimeStamp()
        timestamp.mSampleTime = Float64(sampleTime)
        timestamp.mFlags = .sampleTimeValid
        return timestamp
    }
}
