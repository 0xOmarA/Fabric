import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Tests of `OpenVolumeFiles`, which a disk-image design scene waits on before it detaches its image: it must list a
/// file this process holds on the volume for as long as it is open, and nothing once it closed.
@Suite(.scratchDirectory)
struct OpenVolumeFilesTests {
    /// A file held open on the volume is listed by its path; files of the process elsewhere are not.
    @Test func fileHeldOpenOnTheVolumeIsListed() throws {
        // Arrange
        let image = try DiskImage.create(in: try TestScratch.newFolder(named: "held-disk"))
        defer { image.detach() }
        let elsewhere = try Self.open(try TestScratch.newFolder(named: "held-elsewhere").appending(path: "outside.bin"))
        defer { try? elsewhere.close() }
        let file = image.mountPoint.appending(path: "held.bin", directoryHint: .notDirectory)
        let held = try Self.open(file)
        defer { try? held.close() }

        // Act
        let listed = try OpenVolumeFiles.held(on: image.mountPoint)

        // Assert
        #expect(listed.map { URL(filePath: $0).lastPathComponent } == ["held.bin"])
    }

    /// Once the file is closed, the volume lists nothing.
    @Test func closedFileIsNoLongerListed() throws {
        // Arrange
        let image = try DiskImage.create(in: try TestScratch.newFolder(named: "held-disk"))
        defer { image.detach() }
        let held = try Self.open(image.mountPoint.appending(path: "held.bin", directoryHint: .notDirectory))
        try held.close()

        // Act
        let listed = try OpenVolumeFiles.held(on: image.mountPoint)

        // Assert
        #expect(listed.isEmpty)
    }

    /// Creates `file` and opens it for writing.
    private static func open(_ file: URL) throws -> FileHandle {
        guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil) else {
            throw HarnessFailure.fileSystem(operation: "create held file", path: file.path(percentEncoded: false), reason: "createFile failed")
        }
        return try FileHandle(forWritingTo: file)
    }
}
