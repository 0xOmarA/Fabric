import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Tests of the remainder that corpus row 19's disk-full scene fills after `DiskImage.exhaustSpace`: the running app
/// may take whatever `exhaustSpace` left before the scene gets to it, and the remainder must still reach the full
/// volume instead of failing to create its file.
@Suite(.scratchDirectory)
struct DiskRemainderTests {
    /// The race the scene runs into, made deterministic: another writer (the app's store, in the scene) takes every
    /// byte `exhaustSpace` left, so no new file can be created on the volume; a remainder reserved before the volume
    /// was exhausted still fills without failing, writing nothing, and the volume stays full.
    @Test func remainderReservedBeforeExhaustingFillsAVolumeAnotherWriterAlreadyFilled() throws {
        // Arrange
        let image = try DiskImage.create(in: try TestScratch.newFolder(named: "remainder-disk"))
        defer { image.detach() }
        let competitor = try Self.openCompetitor(on: image.mountPoint)
        defer { try? competitor.close() }
        let remainder = try DiskRemainder.reserve(on: image.mountPoint)
        let remainderFile = remainder.file
        _ = try image.exhaustSpace()
        Self.writeUntilFull(competitor)
        let creatableAfterCompetitor = FileManager.default.createFile(
            atPath: image.mountPoint.appending(path: "late.bin").path(percentEncoded: false), contents: nil)

        // Act
        let written = remainder.fill()

        // Assert
        #expect(creatableAfterCompetitor == false)
        #expect(written == 0)
        #expect(FileManager.default.fileExists(atPath: remainderFile.path(percentEncoded: false)))
        #expect(throws: (any Error).self) {
            try Data(count: 4_096).write(to: image.mountPoint.appending(path: "overflow.bin"))
        }
    }

    /// With room left after `exhaustSpace` (its 256 KB writes stop short of the volume's last bytes), the remainder
    /// takes that room, so the next 4 KB write anywhere on the volume fails.
    @Test func remainderTakesWhatExhaustingLeftSoTheNextWriteFails() throws {
        // Arrange
        let image = try DiskImage.create(in: try TestScratch.newFolder(named: "remainder-disk"))
        defer { image.detach() }
        let remainder = try DiskRemainder.reserve(on: image.mountPoint)
        _ = try image.exhaustSpace()

        // Act
        let written = remainder.fill()

        // Assert
        #expect(written > 0)
        #expect(throws: (any Error).self) {
            try Data(count: 4_096).write(to: image.mountPoint.appending(path: "overflow.bin"))
        }
    }

    /// Creates and opens the file the other writer fills, while the volume still has room, so that writer's own
    /// creation never depends on what `exhaustSpace` leaves.
    private static func openCompetitor(on volume: URL) throws -> FileHandle {
        let file = volume.appending(path: "competitor.bin", directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil) else {
            throw HarnessFailure.diskImage(command: "create competitor", reason: file.path(percentEncoded: false))
        }
        return try FileHandle(forWritingTo: file)
    }

    /// Writes 4 KB chunks through `handle` until one fails with no space left, as the app's store does in the scene.
    private static func writeUntilFull(_ handle: FileHandle) {
        let chunk = Data(count: 4_096)
        while (try? handle.write(contentsOf: chunk)) != nil {}
    }
}
