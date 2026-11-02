package import Foundation
internal import AVKit
internal import FabricCore

/// The suite's media playback check (`Fabric --self-test media`, CR-W12-88): one local audio file decoded through
/// AVFoundation's asset reader, the decoders the media viewer's `AVPlayer` uses, and then played in an `AVPlayer` at
/// volume zero until its item is ready and the player's time control reads playing. A bundle signed with the hardened
/// runtime and library validation must still load both the decoders and the audio output, which this shows without a
/// window. `AVPlayer` takes the rate of `play()` at once, even for a file that is no media, so the check waits on the
/// item's and the player's own state (KVO) instead, and has no bound of its own: the self-test's `SelfTest.bound` ends
/// a player that never gets there.
///
/// ```swift
/// guard case .decoded = await MediaPlaybackCheck.decode(ring) else { ... }
/// guard case .playing = await MediaPlaybackCheck.startPlaying(ring) else { ... }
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

    /// Plays `file` in an `AVPlayer` at volume zero until the player plays it or it fails, then pauses it; answers which.
    /// Every change of the item's status, the player's status and its time control wakes the wait, which reads the
    /// state again (a `TrackedStream`, so a manual clock sees the wait); cancelling the calling task ends it as refused.
    @concurrent package static func startPlaying(_ file: URL) async -> MediaPlaybackStart {
        let item = AVPlayerItem(url: file)
        let player = AVPlayer(playerItem: item)
        player.volume = 0
        let changes = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let continuation = changes.continuation
        let observations = [
            item.observe(\.status) { _, _ in continuation.yield(()) },
            player.observe(\.status) { _, _ in continuation.yield(()) },
            player.observe(\.timeControlStatus) { _, _ in continuation.yield(()) },
        ]
        player.play()
        continuation.yield(())
        let outcome = await settled(player, playing: item, wakeups: changes.stream)
        for observation in observations {
            observation.invalidate()
        }
        player.pause()
        return outcome
    }

    /// How `player`, playing `item`, settles: read again at every wake-up; refused when the wake-ups end first, which
    /// only the calling task's cancellation does.
    private static func settled(_ player: AVPlayer, playing item: AVPlayerItem, wakeups: TrackedStream<Void>) async -> MediaPlaybackStart {
        for await _ in wakeups {
            if case .settled(let outcome) = reading(of: player, playing: item) {
                return outcome
            }
        }
        return .refused("the wait for the player was cancelled")
    }

    /// Where `player`, playing `item`, stands: failed, playing, or not there yet.
    private static func reading(of player: AVPlayer, playing item: AVPlayerItem) -> PlayerReading {
        if item.status == .failed {
            return .settled(.refused(item.error.map { String(describing: $0) } ?? "the item failed"))
        }
        if player.status == .failed {
            return .settled(.refused(player.error.map { String(describing: $0) } ?? "the player failed"))
        }
        guard item.status == .readyToPlay, player.timeControlStatus == .playing else {
            return .waiting
        }
        return .settled(.playing)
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

/// Whether a player played the file.
nonisolated package enum MediaPlaybackStart: Sendable, Equatable {
    /// The item was ready and the player's time control read playing.
    case playing
    /// The item or the player failed, for this reason, or the wait was cancelled.
    case refused(String)
}

/// One reading of a player while `MediaPlaybackCheck.startPlaying` waits for it.
nonisolated private enum PlayerReading {
    /// Neither playing nor failed yet.
    case waiting
    /// Done: playing or refused.
    case settled(MediaPlaybackStart)
}
