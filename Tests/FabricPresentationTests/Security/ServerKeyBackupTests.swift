import FabricAPI
import FabricE2EE
import FabricPresentation
import Testing

/// What Settings reads of the server's backup when the version is one Fabric cannot use (the audit's Y-1): the server
/// holds a backup, so Settings never offers to create one as if it had none.
struct ServerKeyBackupTests {
    /// An unusable version is a backup the server holds; no backup and an unread one stay as they were.
    @Test func anUnusableVersionIsABackupTheServerHolds() throws {
        // Arrange
        let version = try BackupVersionID("2")

        // Act
        let unusable = ServerKeyBackup(.unusable(version))
        let absent = ServerKeyBackup(.absent)
        let notRead = ServerKeyBackup(.notRead)

        // Assert
        #expect(unusable == .present)
        #expect(absent == .absent)
        #expect(notRead == .notRead)
    }
}
