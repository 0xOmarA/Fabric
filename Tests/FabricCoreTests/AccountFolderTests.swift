import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The folders inside an account directory (backbone 3.1; EI 1.11; CR-W13-71): `AccountFolder.create` makes the missing
/// levels below the account directory one at a time and never the account directory itself, so a writer that comes
/// after the logout journal's wipe cannot bring a retired directory back.
@Suite(.scratchDirectory)
struct AccountFolderTests {
    /// The account key of every case.
    static let account = "0123456789abcdef0123456789abcdef"

    /// Under an account directory that holds `staging/` with a staged file, `staging/profile-photo/` is made user-only
    /// and the staged file is kept; a second creation finds every level there and changes nothing.
    @Test func creationMakesTheMissingLevelsAndKeepsTheOnesThere() throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "root")).account(try AccountKey(Self.account))
        try FileManager.default.createDirectory(at: paths.staging, withIntermediateDirectories: true)
        try Data([7]).write(to: paths.staging.appending(path: "staged"))
        let photos = paths.stagingFolder.appending("profile-photo")

        // Act
        try photos.create(.userOnly)
        try photos.create(.userOnly)
        let permissions = try FileManager.default.attributesOfItem(atPath: photos.url.path(percentEncoded: false))[.posixPermissions] as? Int
        let staged = try Data(contentsOf: paths.staging.appending(path: "staged"))

        // Assert
        #expect(photos.url == paths.staging.appending(path: "profile-photo", directoryHint: .isDirectory))
        #expect(permissions == 0o700)
        #expect(staged == Data([7]))
    }

    /// Below an account directory that has no `staging/` yet, `staging/spill/` is made level by level.
    @Test func creationMakesEveryLevelBelowAnAccountDirectoryWithoutThem() throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "root")).account(try AccountKey(Self.account))
        try FileManager.default.createDirectory(at: paths.directory, withIntermediateDirectories: true)

        // Act
        try paths.spillFolder.create(.standard)

        // Assert
        #expect(FileManager.default.fileExists(atPath: paths.spill.path(percentEncoded: false)))
        #expect(paths.spillFolder.url == paths.spill)
        #expect(paths.spillFolder.accountDirectory == paths.directory)
    }

    /// After the wipe moved the account directory to its tombstone, creating `staging/spill/` fails
    /// `accountDirectoryMissing`: `accounts/<key>/` stays absent and the tombstone gains nothing.
    @Test func creationAfterTheWipeRetiredTheAccountDirectoryFailsAndMakesNothing() throws {
        // Arrange
        let root = FabricPaths(root: try TestScratch.newFolder(named: "root"))
        let key = try AccountKey(Self.account)
        let paths = root.account(key)
        try FileManager.default.createDirectory(at: paths.directory, withIntermediateDirectories: true)
        let tombstone = root.accounts.appending(path: ".wipe-" + key.rawValue, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: paths.directory, to: tombstone)

        // Act
        let result = Result { () throws(AccountFolderFailure) in try paths.spillFolder.create(.standard) }

        // Assert
        #expect(throws: AccountFolderFailure.accountDirectoryMissing) { try result.get() }
        #expect(!FileManager.default.fileExists(atPath: paths.directory.path(percentEncoded: false)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: tombstone.path(percentEncoded: false)) == [])
    }

    /// A file where the account directory should be is no missing directory: the creation is refused, and the file stays.
    @Test func creationUnderAFileIsRefusedNotTakenForAMissingDirectory() throws {
        // Arrange
        let root = FabricPaths(root: try TestScratch.newFolder(named: "root"))
        let paths = root.account(try AccountKey(Self.account))
        let file = root.accounts.appending(path: Self.account, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: root.accounts, withIntermediateDirectories: true)
        try Data([1]).write(to: file)

        // Act
        let result = Result { () throws(AccountFolderFailure) in try paths.stagingFolder.create(.standard) }

        // Assert
        #expect(throws: AccountFolderFailure.refused) { try result.get() }
        #expect(try Data(contentsOf: file) == Data([1]))
    }
}
