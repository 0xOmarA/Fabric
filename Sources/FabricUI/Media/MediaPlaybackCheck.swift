package import AVKit
package import Foundation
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

    /// Where `player`, playing `item`, stands: failed with the item's or the player's error, playing, or not there yet.
    private static func reading(of player: AVPlayer, playing item: AVPlayerItem) -> PlayerReading {
        switch standing(item: item.status, player: player.status, timeControl: player.timeControlStatus) {
        case .waiting: .waiting
        case .playing: .settled(.playing)
        case .itemFailed: .settled(.refused(item.error.map { String(describing: $0) } ?? "the item failed"))
        case .playerFailed: .settled(.refused(player.error.map { String(describing: $0) } ?? "the player failed"))
        }
    }

    /// Where a player stands, decided from its three statuses alone, so the rule that makes the self-test's proof (an
    /// item ready to play in a player whose time control reads playing; CR-W12-88) is tested without a player: a failed
    /// item or player settles it at once, and anything short of both conditions, a ready item whose player still waits
    /// to play at the rate included, is still waiting.
    package static func standing(item: AVPlayerItem.Status, player: AVPlayer.Status, timeControl: AVPlayer.TimeControlStatus) -> PlayerStanding {
        if item == .failed {
            return .itemFailed
        }
        if player == .failed {
            return .playerFailed
        }
        guard item == .readyToPlay, timeControl == .playing else {
            return .waiting
        }
        return .playing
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

/// Where a player stands by its statuses (`MediaPlaybackCheck.standing`), before the item's or player's error is read.
nonisolated package enum PlayerStanding: Sendable, Equatable {
    /// Neither failed nor playing yet.
    case waiting
    /// The item is ready to play and the player's time control reads playing.
    case playing
    /// The item failed.
    case itemFailed
    /// The player failed.
    case playerFailed
}

/// One reading of a player while `MediaPlaybackCheck.startPlaying` waits for it.
nonisolated private enum PlayerReading {
    /// Neither playing nor failed yet.
    case waiting
    /// Done: playing or refused.
    case settled(MediaPlaybackStart)
}
