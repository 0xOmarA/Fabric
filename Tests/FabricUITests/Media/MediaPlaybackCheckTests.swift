import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The suite's media playback check (`Fabric --self-test media`, CR-W12-88): the checked-in ring sound decodes through
/// AVFoundation's asset reader to every one of its frames and plays through an offline `AVAudioEngine`, which no audio
/// device backs, so the check makes no sound; the play half measures what it rendered, so a render without sound (a
/// player that never played, a file never scheduled, a silent file) is refused; a file that is no media, or none at
/// all, is refused by both halves. Under the hardened runtime the check runs in `bundledAppIsHardenedAndCallsStillWork`.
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

    /// The ring sound plays: every one of its 400 000 frames renders through the offline engine, and the render carries
    /// the ring's sound, its loudest sample well above silence (0.455 of full scale), which a player node that never
    /// played or a file never scheduled leaves at zero.
    @Test func ringSoundPlaysThroughTheOfflineEngine() async throws {
        // Arrange
        let file = Self.ring

        // Act
        let start = await MediaPlaybackCheck.play(file)

        // Assert
        guard case .played(let frames, let peak) = start else {
            Issue.record("the ring sound did not play: \(start)")
            return
        }
        #expect(frames == 400_000)
        #expect(peak > 0.4 && peak < 0.5, "loudest rendered sample \(peak)")
    }

    /// A file of pure silence decodes to every frame, but its offline render carries no sound, so the player half
    /// refuses it as silent: a render that only succeeded is not a sound that played.
    @Test func silentFileDecodesButIsRefusedAsSilence() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "silence").appending(path: "silence.wav")
        try Self.silentWave(frames: 16_000).write(to: file)

        // Act
        let decoded = await MediaPlaybackCheck.decode(file)
        let start = await MediaPlaybackCheck.play(file)

        // Assert
        #expect(decoded == .decoded(frames: 16_000))
        #expect(start == .refused("the offline render of 16000 frames was silent"))
    }

    /// A text file named like the ring sound is refused by the offline engine's player.
    @Test func playerRefusesAFileThatIsNoMedia() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "not-media").appending(path: "fabric-ring.caf")
        try Data("not a sound".utf8).write(to: file)

        // Act
        let start = await MediaPlaybackCheck.play(file)

        // Assert
        guard case .refused = start else {
            Issue.record("a text file played: \(start)")
            return
        }
    }

    /// A file that does not exist is refused by the offline engine's player.
    @Test func playerRefusesAMissingFile() async throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "missing").appending(path: "fabric-ring.caf")

        // Act
        let start = await MediaPlaybackCheck.play(file)

        // Assert
        guard case .refused = start else {
            Issue.record("a missing file played: \(start)")
            return
        }
    }

    /// A 16 kHz mono 16-bit PCM WAVE file of `frames` zero samples.
    private static func silentWave(frames: Int) -> Data {
        let rate = 16_000
        let bytes = frames * 2
        var data = Data("RIFF".utf8)
        data.append(contentsOf: Self.littleEndian(UInt32(36 + bytes)))
        data.append(contentsOf: Data("WAVEfmt ".utf8))
        data.append(contentsOf: Self.littleEndian(UInt32(16)))
        data.append(contentsOf: Self.littleEndian(UInt16(1)))
        data.append(contentsOf: Self.littleEndian(UInt16(1)))
        data.append(contentsOf: Self.littleEndian(UInt32(rate)))
        data.append(contentsOf: Self.littleEndian(UInt32(rate * 2)))
        data.append(contentsOf: Self.littleEndian(UInt16(2)))
        data.append(contentsOf: Self.littleEndian(UInt16(16)))
        data.append(contentsOf: Data("data".utf8))
        data.append(contentsOf: Self.littleEndian(UInt32(bytes)))
        data.append(Data(count: bytes))
        return data
    }

    /// The little-endian bytes of `value`.
    private static func littleEndian<Value: FixedWidthInteger>(_ value: Value) -> [UInt8] {
        (0..<Value.bitWidth / 8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
}
