import FabricMedia
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The temporary plaintext area's files (ES 1.5.6): a file whose delete fails is still deleted when its account's
/// media close.
@Suite(.scratchDirectory)
struct TemporaryPlaintextTests {
    /// A decrypted file whose consumer closes it while its folder refuses deletes: the file stays followed, and once the
    /// folder lets deletes through again, the account's media closing deletes it. Before, the failed close dropped it
    /// from the ledger, so it stayed on disk until the next launch's sweep.
    @Test func aFileWhoseDeleteFailedIsDeletedWhenItsAccountsMediaClose() throws {
        // Arrange
        let area = TemporaryPlaintextArea(root: try TestScratch.newFolder(named: "plaintext"), processID: 4_242)
        let file = try area.create()
        let folder = area.directory.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        file.close()
        let followed = area.openFiles
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)

        // Act
        let removed = area.removeAll()

        // Assert
        #expect(followed == [file.url])
        #expect(removed == 1)
        #expect(!FileManager.default.fileExists(atPath: file.url.path(percentEncoded: false)))
    }
}
