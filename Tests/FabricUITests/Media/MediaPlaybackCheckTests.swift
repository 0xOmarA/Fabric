import AVFoundation
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The suite's media playback check (`Fabric --self-test media`, CR-W12-88): the checked-in ring sound decodes through
/// AVFoundation's asset reader to every one of its frames and plays in an `AVPlayer`, and a file that is no media, or
/// none at all, is refused by both halves. Under the hardened runtime the check runs in
/// `bundledAppIsHardenedAndCallsStillWork`. The rule that decides when a player plays (`MediaPlaybackCheck.standing`) is
/// checked on its statuses alone: only a ready item in a player whose time control reads playing counts.
@Suite(.scratchDirectory)
struct MediaPlaybackCheckTests {
    /// The ring sound the bundle carries in `Contents/Resources/Sounds`.
    private static let ring = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Packaging/Sounds/fabric-ring.caf")

    /// The 25 s mono ring at 16 kHz decodes to its 400 000 valid frames.
    @Test func ringSoundDecodesToEveryFrame() async {
        // Arrange
        let file = Self.ring

        // Act
        let outcome = await MediaPlaybackCheck.decode(file)

        // Assert
        #expect(outcome == .decoded(frames: 400_000))
    }

    /// A text file named like the ring sound is refused, never counted as decoded.
    @Test func fileThatIsNoMediaIsRefused() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "not-media").appending(path: "fabric-ring.caf")
        try Data("not a sound".utf8).write(to: file)

        // Act
        let outcome = await MediaPlaybackCheck.decode(file)

        // Assert
        guard case .failed = outcome else {
            Issue.record("a text file decoded: \(outcome)")
            return
        }
    }

    /// The ring sound plays: its item gets ready and the player's time control reads playing.
    @Test func ringSoundPlaysInAPlayer() async {
        // Arrange
        let file = Self.ring

        // Act
        let start = await MediaPlaybackCheck.startPlaying(file)

        // Assert
        #expect(start == .playing)
    }

    /// A text file named like the ring sound is refused by the player, although `play()` sets its rate at once.
    @Test func playerRefusesAFileThatIsNoMedia() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "not-media").appending(path: "fabric-ring.caf")
        try Data("not a sound".utf8).write(to: file)

        // Act
        let start = await MediaPlaybackCheck.startPlaying(file)

        // Assert
        guard case .refused = start else {
            Issue.record("a text file played: \(start)")
            return
        }
    }

    /// A file that does not exist is refused by the player.
    @Test func playerRefusesAMissingFile() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "missing").appending(path: "fabric-ring.caf")

        // Act
        let start = await MediaPlaybackCheck.startPlaying(file)

        // Assert
        guard case .refused = start else {
            Issue.record("a missing file played: \(start)")
            return
        }
    }

    /// A ready item whose player still waits to play at the rate is waiting, not playing: `play()` sets the rate at
    /// once, and only the time control's playing shows the audio output took the item.
    @Test func readyItemWaitingToPlayAtTheRateIsStillWaiting() {
        // Arrange
        let timeControl = AVPlayer.TimeControlStatus.waitingToPlayAtSpecifiedRate

        // Act
        let standing = MediaPlaybackCheck.standing(item: .readyToPlay, player: .readyToPlay, timeControl: timeControl)

        // Assert
        #expect(standing == .waiting)
    }

    /// An item that is not ready yet is waiting, although the player's time control already reads playing.
    @Test func itemNotReadyIsStillWaitingWhileTheTimeControlPlays() {
        // Arrange
        let item = AVPlayerItem.Status.unknown

        // Act
        let standing = MediaPlaybackCheck.standing(item: item, player: .readyToPlay, timeControl: .playing)

        // Assert
        #expect(standing == .waiting)
    }

    /// A ready item in a player whose time control reads playing is playing.
    @Test func readyItemWhoseTimeControlPlaysIsPlaying() {
        // Arrange
        let timeControl = AVPlayer.TimeControlStatus.playing

        // Act
        let standing = MediaPlaybackCheck.standing(item: .readyToPlay, player: .readyToPlay, timeControl: timeControl)

        // Assert
        #expect(standing == .playing)
    }

    /// A failed item or player settles the wait as that failure, whatever the time control reads.
    @Test func failedItemOrPlayerSettlesAsItsFailure() {
        // Arrange
        let timeControl = AVPlayer.TimeControlStatus.playing

        // Act
        let failedItem = MediaPlaybackCheck.standing(item: .failed, player: .readyToPlay, timeControl: timeControl)
        let failedPlayer = MediaPlaybackCheck.standing(item: .readyToPlay, player: .failed, timeControl: timeControl)

        // Assert
        #expect(failedItem == .itemFailed)
        #expect(failedPlayer == .playerFailed)
    }
}
