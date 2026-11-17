import FabricAppRole
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Save to File… of the recovery key holds the key on disk before the page says so (`RecoveryKeyFile`).
@MainActor
@Suite(.scratchDirectory)
struct RecoveryKeyFileTests {
    /// The file holds the key and a line break, read back equal; writing again replaces it whole.
    @Test func theFileHoldsExactlyTheKey() throws {
        // Arrange
        let url = try TestScratch.newFolder(named: "key-file").appending(path: "Fabric Recovery Key.txt")

        // Act
        try RecoveryKeyFile.write("EsTc LW2K PGiF", to: url)
        try RecoveryKeyFile.write("EsTd AAAA", to: url)
        let read = try String(contentsOf: url, encoding: .utf8)

        // Assert
        #expect(read == "EsTd AAAA\n")
    }

    /// A place that cannot be written is a failure, never a silent success.
    @Test func aPlaceThatCannotBeWrittenFails() throws {
        // Arrange
        let url = try TestScratch.newFolder(named: "key-file").appending(path: "gone").appending(path: "key.txt")

        // Act
        let outcome: RecoveryKeyFileFailure?
        do throws(RecoveryKeyFileFailure) {
            try RecoveryKeyFile.write("EsTc LW2K", to: url)
            outcome = nil
        } catch {
            outcome = error
        }

        // Assert
        #expect(outcome == .notWritten)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
