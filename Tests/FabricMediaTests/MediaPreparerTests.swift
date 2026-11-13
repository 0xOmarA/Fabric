import FabricAPI
import FabricCore
import FabricCrypto
import FabricMedia
import FabricProtocol
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Preparing a video or audio send (ES 1.5.7): the AVFoundation half that stayed in FabricMedia (CR-W12-60). The image
/// and file cases moved with the preparation core to FabricSyncTests' `AttachmentPreparerTests`.
@Suite(.scratchDirectory) struct MediaPreparerTests {
    /// An audio file AVFoundation reads is prepared here and staged through FabricAPI's one staging writer: an `m.audio`
    /// plan with its measured duration, no thumbnail, a random 32-digit staged name, and a key that opens the ciphertext
    /// to exactly the file's bytes.
    @Test func audioIsStagedThroughTheStagingWriterWithItsDuration() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let source = scratch.appending(path: "note.wav")
        let wave = Self.wave(sampleRate: 8_000, samples: 4_000)
        try wave.write(to: source)
        let staging = AccountFolder(["staging"], in: scratch)
        let preparer = MediaPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))

        // Act
        let preparation = try await preparer.prepare(source, name: "note.wav")

        // Assert
        guard case .prepared(let plan) = preparation else {
            Issue.record("expected an audio plan, got \(preparation)")
            return
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: staging.url.path(percentEncoded: false))
        #expect(plan.kind == .audio)
        #expect(plan.duration == .measured(try MediaDuration(milliseconds: 500)))
        #expect(plan.thumbnail == .unavailable(.notApplicable))
        #expect(names == [plan.content.staged.file.url.lastPathComponent])
        #expect(names.allSatisfy { $0.count == 32 && $0.allSatisfy { "0123456789abcdef".contains($0) } })
        #expect(try Self.decrypt(plan.content.staged) == wave)
    }

    /// A file AVFoundation reads no track in is not this half's: nothing is staged and the caller sends it as a file.
    @Test func fileWithoutAudioOrVideoIsLeftToTheCore() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "media")
        let source = scratch.appending(path: "notes.txt")
        try Data(String(repeating: "notes\n", count: 50).utf8).write(to: source)
        let staging = AccountFolder(["staging"], in: scratch)
        let preparer = MediaPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))

        // Act
        let preparation = try await preparer.prepare(source, name: "notes.txt")

        // Assert
        #expect(preparation == .notAudioVisual)
        #expect(!FileManager.default.fileExists(atPath: staging.url.path(percentEncoded: false)))
    }

    /// A duration AVFoundation could not load is no duration, never a measured zero declared as
    /// `info.duration: 0`.
    @Test func durationThatCannotBeLoadedIsNone() {
        // Arrange
        let loaded = Double?.none

        // Act
        let duration = AttachmentDuration(loadedSeconds: loaded)

        // Assert
        #expect(duration == .none)
    }

    /// A loaded duration is measured in whole milliseconds; an indefinite (NaN), infinite or negative one is
    /// no duration.
    @Test(arguments: [
        LoadedDurationCase(seconds: 2.5, expected: 2_500),
        LoadedDurationCase(seconds: 0, expected: 0),
        LoadedDurationCase(seconds: .nan, expected: nil),
        LoadedDurationCase(seconds: .infinity, expected: nil),
        LoadedDurationCase(seconds: -1, expected: nil),
    ])
    func loadedDurationIsMeasuredInWholeMilliseconds(_ sample: LoadedDurationCase) throws {
        // Arrange
        let expected =
            try sample.expected.map { try AttachmentDuration.measured(MediaDuration(milliseconds: $0)) } ?? AttachmentDuration.none

        // Act
        let duration = AttachmentDuration(loadedSeconds: sample.seconds)

        // Assert
        #expect(duration == expected)
    }

    /// A mono 16-bit PCM WAVE file of `samples` silent samples at `sampleRate`.
    private static func wave(sampleRate: UInt32, samples: UInt32) -> Data {
        let bytes = samples * 2
        let header =
            Array("RIFF".utf8) + littleEndian(36 + bytes) + Array("WAVEfmt ".utf8) + littleEndian(16) + [1, 0, 1, 0]
            + littleEndian(sampleRate) + littleEndian(sampleRate * 2) + [2, 0, 16, 0] + Array("data".utf8) + littleEndian(bytes)
        return Data(header + Array(repeating: 0, count: Int(bytes)))
    }

    /// Four little-endian bytes.
    private static func littleEndian(_ value: UInt32) -> [UInt8] {
        [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// The plaintext of staged ciphertext.
    private static func decrypt(_ staged: StagedCiphertext) throws -> Data {
        let verdict = try AttachmentCipher.decrypt(
            source: FixtureBytes(data: try Data(contentsOf: staged.file.url)), encryption: staged.encryption, into: MemoryAttachmentSink())
        guard case .hashMatches(let sink) = verdict else {
            throw StagedDecryptionFailure.hashMismatch
        }
        return Data(sink.bytes)
    }
}

/// A duration as AVFoundation reported it and the milliseconds it should be measured as (`nil`: none).
struct LoadedDurationCase: Sendable, CustomTestStringConvertible {
    /// The reported seconds.
    let seconds: Double
    /// The expected milliseconds.
    let expected: Int64?

    /// The seconds, as the test's name.
    var testDescription: String { "\(seconds) s" }
}

/// Why staged ciphertext did not open.
enum StagedDecryptionFailure: Error {
    /// The hash did not match.
    case hashMismatch
}
