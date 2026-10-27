import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Tests of `DesignDiskImages.release`, which keeps a disk-image scene's image attached while the process still holds
/// a file on it, so a later image never gets its device number while a store is open there.
@Suite(.scratchDirectory)
struct DesignDiskImagesTests {
    /// An image released with a file still open on it stays mounted, and the next release, after the file closed,
    /// detaches it.
    @Test func imageWithAnOpenFileStaysAttachedUntilALaterReleaseFindsItClosed() throws {
        // Arrange
        let held = try DesignDiskImages.create()
        let file = held.mountPoint.appending(path: "held.bin", directoryHint: .notDirectory)
        try Self.create(file)
        let handle = try FileHandle(forWritingTo: file)
        try DesignDiskImages.release(held)
        let mountedWhileOpen = FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        try handle.close()
        let later = try DesignDiskImages.create()

        // Act
        try DesignDiskImages.release(later)

        // Assert
        #expect(mountedWhileOpen)
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    /// An image released with no file open on it is detached at once: its files are gone from the mount point.
    @Test func imageWithNoOpenFileIsDetachedAtOnce() throws {
        // Arrange
        let image = try DesignDiskImages.create()
        let file = image.mountPoint.appending(path: "closed.bin", directoryHint: .notDirectory)
        try Self.create(file)

        // Act
        try DesignDiskImages.release(image)

        // Assert
        #expect(!FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
    }

    /// Creates the empty file `file`.
    private static func create(_ file: URL) throws {
        guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil) else {
            throw HarnessFailure.fileSystem(operation: "create test file", path: file.path(percentEncoded: false), reason: "createFile failed")
        }
    }
}
