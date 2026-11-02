import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The decoding half of the suite's media playback check (`Fabric --self-test media`, CR-W12-88): the checked-in ring
/// sound decodes through AVFoundation's asset reader to every one of its frames, and a file that is no media is
/// refused. Starting the player needs the bundle and runs in `bundledAppIsHardenedAndCallsStillWork`.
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
}
