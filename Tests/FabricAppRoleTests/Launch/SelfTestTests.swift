@testable import FabricAppRole
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import Testing

/// The suite self-tests of the app role (backbone 1.4.1, ES-S2, CR-W12-88): which one `--self-test` names, and how the
/// media self-test's two steps decide its outcome: the checked-in ring sound is decoded for real, and the player step is
/// injected, so a sound that decodes but does not play fails it. The bundle's own runs, with the real player, are AA-P5's
/// main-executable leg and `bundledAppIsHardenedAndCallsStillWork`.
@Suite(.scratchDirectory)
struct SelfTestTests {
    /// The ring sound the bundle carries in `Contents/Resources/Sounds`.
    private static let ring = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Packaging/Sounds/fabric-ring.caf")

    /// No self-test is chosen by `.none`; every other choice chooses its own.
    @Test func eachChoiceSelectsItsOwnSelfTest() {
        // Arrange
        let choices: [SelfTestChoice] = [.none, .webrtc, .media, .deliveredNotifications, .removeNotifications]

        // Act
        let selected = choices.map(SelfTest.init)

        // Assert
        #expect(selected == [nil, .webrtc, .media, .deliveredNotifications, .removeNotifications])
    }

    /// A bundle without the ring sound, and a "ring sound" that is no media at all, each fail the media self-test with
    /// `EXIT_FAILURE` and one `selfTest` failure naming why: the missing file, and for the text file the decoder's
    /// reason (AVFoundation cannot read its tracks, `MediaDecodeFailure.unreadable`, whose error text names the
    /// scratch file and so is matched by its case); the player, which would play anything, is never given either.
    @Test func mediaSelfTestFailsWithoutAPlayableSound() async throws {
        // Arrange
        let text = try TestScratch.newFolder(named: "not-media").appending(path: "fabric-ring.caf")
        try Data("not a sound".utf8).write(to: text)
        let missing = RecordedMilestones()
        let unplayable = RecordedMilestones()
        let played = PlayedFiles()
        let player: @Sendable (URL) async -> MediaPlaybackStart = { file in
            played.add(file)
            return .played(frames: 400_000, peak: 0.5)
        }

        // Act
        let missingStatus = await SelfTest.media(recording: missing, sound: nil, player: player)
        let unplayableStatus = await SelfTest.media(recording: unplayable, sound: text, player: player)

        // Assert
        #expect(missingStatus == EXIT_FAILURE)
        #expect(missing.milestones == [.selfTest(.failed("the bundle has no Sounds/fabric-ring.caf"))])
        #expect(unplayableStatus == EXIT_FAILURE)
        #expect(unplayable.milestones.count == 1)
        guard case .selfTest(.failed(let reason)) = unplayable.milestones.first else {
            Issue.record("the text file did not fail the self-test: \(unplayable.milestones)")
            return
        }
        #expect(reason.hasPrefix("unreadable("), "not the decoder's reason: \(reason)")
        #expect(played.files.isEmpty)
    }

    /// The ring sound decodes, but a player that refuses it fails the media self-test with `EXIT_FAILURE` and the
    /// player's reason: decoding alone does not show that the audio output loads.
    @Test func mediaSelfTestFailsWhenThePlayerRefusesADecodedSound() async {
        // Arrange
        let recording = RecordedMilestones()
        let reason = "the audio output refused the item"

        // Act
        let status = await SelfTest.media(recording: recording, sound: Self.ring) { _ in .refused(reason) }

        // Assert
        #expect(status == EXIT_FAILURE)
        #expect(recording.milestones == [.selfTest(.failed(reason))])
    }

    /// The ring sound decodes and the player plays it: the media self-test passes with `EXIT_SUCCESS`, the player
    /// given the ring sound itself.
    @Test func mediaSelfTestPassesWhenTheRingSoundDecodesAndPlays() async {
        // Arrange
        let recording = RecordedMilestones()
        let played = PlayedFiles()

        // Act
        let status = await SelfTest.media(recording: recording, sound: Self.ring) { file in
            played.add(file)
            return .played(frames: 400_000, peak: 0.5)
        }

        // Assert
        #expect(status == EXIT_SUCCESS)
        #expect(recording.milestones == [.selfTest(.passed)])
        #expect(played.files == [Self.ring])
    }
}

/// The files an injected player step was given, in order.
private final class PlayedFiles: Sendable {
    /// The files so far.
    private let given = Mutex<[URL]>([])

    /// Every file given so far.
    var files: [URL] {
        given.withLock { $0 }
    }

    /// Records `file`.
    func add(_ file: URL) {
        given.withLock { $0.append(file) }
    }
}
