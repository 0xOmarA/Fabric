@testable import FabricAppRole
import FabricMedia
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Clear Media Cache… in Settings (3.24.7) over caches whose files can or cannot all be deleted.
@Suite(.scratchDirectory)
struct MediaCacheClearTests {
    /// A cache whose folder refuses deletes reports failure so Settings can show its error. A cache that clears
    /// reports success.
    @Test func aCacheWhoseFilesStaySaysSoAfterTheClear() async throws {
        // Arrange
        let stuck = DiskMediaCache(directory: try TestScratch.newFolder(named: "stuck").appending(path: "media"))
        let clean = DiskMediaCache(directory: try TestScratch.newFolder(named: "clean").appending(path: "media"))
        try await stuck.prepareDirectory()
        try await clean.prepareDirectory()
        try Data("x".utf8).write(to: stuck.directory.appending(path: "left.bin", directoryHint: .notDirectory))
        let folder = stuck.directory.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)

        // Act
        let withStuck = await SettingsMediaCache.clear([clean, stuck])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        let withoutStuck = await SettingsMediaCache.clear([clean])

        // Assert
        #expect(!withStuck)
        #expect(withoutStuck)
    }
}
