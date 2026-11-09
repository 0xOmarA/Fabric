internal import AVKit
package import Foundation

/// The suite's media playback check (`Fabric --self-test media`, CR-W12-88): one local audio file decoded through
/// AVFoundation's asset reader, the decoders the media viewer's `AVPlayer` uses, and then played through an
/// `AVAudioEngine` in offline manual rendering mode, whose player node schedules the file and whose mixer renders every
/// frame of it into memory. A bundle signed with the hardened runtime and library validation must still load both the
/// decoders and the audio render path, which this shows without a window. The check runs only in tests and suite
/// bundles, which make no sound and open no device: an engine in manual rendering mode is disconnected from every audio
/// device, so nothing reaches a speaker, on a server without one as on the Mac.
///
/// An offline render succeeds with pure silence when the player node never plays or the file was never scheduled, so
/// a render that succeeded proves nothing by itself: the check measures every rendered sample
/// (`RenderedPeakIsland`) and counts the file as played only when the render carried sound, its loudest sample above
/// zero.
///
/// ```swift
/// guard case .decoded = await MediaPlaybackCheck.decode(ring) else { ... }
/// guard case .played(_, let peak) = await MediaPlaybackCheck.play(ring), peak > 0 else { ... }
/// ```
nonisolated package enum MediaPlaybackCheck {
    /// The most frames the offline engine renders in one call.
    private static let renderSlice: AVAudioFrameCount = 4_096

    /// Decodes every audio sample of `file` into linear PCM and answers how many frames came out.
    @concurrent package static func decode(_ file: URL) async -> MediaDecodeOutcome {
        let asset = AVURLAsset(url: file)
        let playable: Bool
        let tracks: [AVAssetTrack]
        do {
            playable = try await asset.load(.isPlayable)
            tracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            return .failed(.unreadable(String(describing: error)))
        }
        guard playable else {
            return .failed(.notPlayable)
        }
        guard let track = tracks.first else {
            return .failed(.noAudioTrack)
        }
        return read(track, of: asset)
    }

    /// Plays `file` through an `AVAudioEngine` in offline manual rendering mode, which no audio device backs: the
    /// engine is put in that mode before any node is touched, a player node schedules the whole file into the main
    /// mixer, and the engine renders it slice by slice into a buffer that goes nowhere, whose loudest sample each slice
    /// is measured. Played, with the frames rendered and the loudest sample, when every frame of the file rendered and
    /// the render carried sound; refused with the reason when the file does not open, the engine refuses a step, a
    /// render fails or the whole render was silent (a player that never played, a file never scheduled).
    @concurrent package static func play(_ file: URL) async -> MediaPlaybackStart {
        playOffline(file)
    }

    /// `play(_:)`'s work, synchronous, so the player node's completion-handler scheduling is the one called.
    private static func playOffline(_ file: URL) -> MediaPlaybackStart {
        let audio: AVAudioFile
        do {
            audio = try AVAudioFile(forReading: file)
        } catch {
            return .refused(String(describing: error))
        }
        let format = audio.processingFormat
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: renderSlice)
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            try engine.start()
        } catch {
            return .refused(String(describing: error))
        }
        defer {
            player.stop()
            engine.stop()
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            return .refused("the offline engine has no buffer for its format")
        }
        player.scheduleFile(audio, at: nil)
        player.play()
        return render(audio.length, of: engine, into: buffer)
    }

    /// Renders `length` frames of `engine` into `buffer`, one slice at a time, measuring each slice's loudest sample.
    private static func render(_ length: AVAudioFramePosition, of engine: AVAudioEngine, into buffer: AVAudioPCMBuffer) -> MediaPlaybackStart {
        var frames = 0
        var peak: Float = 0
        while engine.manualRenderingSampleTime < length {
            let left = AVAudioFrameCount(clamping: length - engine.manualRenderingSampleTime)
            let status: AVAudioEngineManualRenderingStatus
            do {
                status = try engine.renderOffline(min(left, buffer.frameCapacity), to: buffer)
            } catch {
                return .refused(String(describing: error))
            }
            switch status {
            case .success:
                guard let loudest = RenderedPeakIsland.peak(of: buffer) else {
                    return .refused("the offline render is not in a float format")
                }
                frames += Int(buffer.frameLength)
                peak = max(peak, loudest)
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext, .error:
                return .refused("the offline render stopped as \(status.rawValue)")
            @unknown default:
                return .refused("the offline render stopped as \(status.rawValue)")
            }
        }
        guard peak > 0 else {
            return .refused("the offline render of \(frames) frames was silent")
        }
        return .played(frames: frames, peak: peak)
    }

    /// Reads `track` of `asset` to its end as linear PCM.
    private static func read(_ track: AVAssetTrack, of asset: AVURLAsset) -> MediaDecodeOutcome {
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            return .failed(.readerRefused(String(describing: error)))
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        guard reader.canAdd(output) else {
            return .failed(.readerRefused("the reader cannot add a linear PCM output"))
        }
        reader.add(output)
        guard reader.startReading() else {
            return .failed(.readerRefused(reader.error.map { String(describing: $0) } ?? "the reader did not start"))
        }
        var frames = 0
        while let buffer = output.copyNextSampleBuffer() {
            let sum = frames.addingReportingOverflow(CMSampleBufferGetNumSamples(buffer))
            frames = sum.overflow ? Int.max : sum.partialValue
        }
        guard reader.status == .completed else {
            return .failed(.readFailed(reader.error.map { String(describing: $0) } ?? "the reader stopped as \(reader.status.rawValue)"))
        }
        guard frames > 0 else {
            return .failed(.noFrames)
        }
        return .decoded(frames: frames)
    }
}

/// What decoding a file produced.
nonisolated package enum MediaDecodeOutcome: Sendable, Equatable {
    /// Every sample decoded: this many PCM frames.
    case decoded(frames: Int)
    /// Decoding failed.
    case failed(MediaDecodeFailure)
}

/// Why a file did not decode.
nonisolated package enum MediaDecodeFailure: Sendable, Equatable {
    /// AVFoundation could not read the file's properties.
    case unreadable(String)
    /// AVFoundation reads the file as not playable.
    case notPlayable
    /// The file has no audio track.
    case noAudioTrack
    /// The asset reader refused the file or the output.
    case readerRefused(String)
    /// Reading stopped before the end.
    case readFailed(String)
    /// The track decoded to no frames.
    case noFrames
}

/// Whether a file played.
nonisolated package enum MediaPlaybackStart: Sendable, Equatable {
    /// Every frame of the file rendered through the audio render path, `frames` frames in all, and the render carried
    /// sound: `peak` is the magnitude of its loudest sample, above zero (1 is full scale).
    case played(frames: Int, peak: Float)
    /// The file did not open, the render path refused it or rendered it as silence, for this reason.
    case refused(String)
}
