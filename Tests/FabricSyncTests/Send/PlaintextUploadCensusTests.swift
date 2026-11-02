import FabricCore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// A file sent to an unencrypted room is decrypted from its staged ciphertext into a temporary file for the upload (DC
/// 12.5 `decryptForUpload`), and that decryption counts in the send context's census (backbone 6.4, CR-W13-70): the
/// chunks it holds in `crypto.attachmentChunks` and its open file in `files.open`, both back to nothing once the upload
/// step ended.
@Suite(.scratchDirectory)
struct PlaintextUploadCensusTests {
    /// A 300 000-byte file is decrypted in one chunk, the census metering the ciphertext chunk and the plaintext made of
    /// it (600 000 bytes at the peak), and its temporary file in `files.open`; once the item is sent the census holds no
    /// chunk and no open file.
    @Test func plaintextUploadDecryptsInTheContextCensusAndReleasesWhatItHeld() async throws {
        // Arrange
        let census = ResourceCensus.standalone()
        let harness = try await SendHarness.make(census: census)
        let before = census.snapshot()
        let send = try SendLimitFailureTests.media(try SendLimitFailureTests.stage(Data(repeating: 7, count: 300_000), into: harness.staging))
        try await harness.submit(send)

        // Act
        try await harness.runEngine(on: ManualTimeSource().timeSource, until: SendFailureTests.settled(send.transaction))
        let after = census.snapshot()

        // Assert
        #expect(after.peak(of: CensusName("crypto.attachmentChunks")) == 600_000)
        #expect(after.counts.keys.contains(.live(CensusName("files.open"))))
        #expect(harness.server.uploads.count == 1)
        #expect(try after.difference(from: before).isEmpty)
    }
}
