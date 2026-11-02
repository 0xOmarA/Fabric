package import Foundation
internal import AVKit

/// The suite's media playback check (`Fabric --self-test media`, CR-W12-88): one local audio file decoded through
/// AVFoundation's asset reader, the decoders the media viewer's `AVPlayer` uses, and then started in an `AVPlayer` at
/// volume zero. A bundle signed with the hardened runtime and library validation must still load both the decoders
/// and the audio output, which this shows without a window and without waiting on the playback clock.
///
/// ```swift
/// guard case .decoded = await MediaPlaybackCheck.decode(ring) else { ... }
/// guard case .playing = MediaPlaybackCheck.startPlaying(ring) else { ... }
/// ```
nonisolated package enum MediaPlaybackCheck {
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

    /// Starts `file` in an `AVPlayer` at volume zero and stops it again; answers whether the player took the play.
    package static func startPlaying(_ file: URL) -> MediaPlaybackStart {
        let player = AVPlayer(url: file)
        player.volume = 0
        player.play()
        let rate = player.rate
        let failure = player.error.map { String(describing: $0) }
        player.pause()
        if let failure {
            return .refused(failure)
        }
        return rate > 0 ? .playing : .refused("the player's rate stayed \(rate)")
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

/// Whether a player took the play.
nonisolated package enum MediaPlaybackStart: Sendable, Equatable {
    /// The player is playing.
    case playing
    /// The player refused, for this reason.
    case refused(String)
}
