import FabricE2EE
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// A key export never empties the file the user chose to replace before the new one is complete (EI 1.31): the new
/// file takes its place in one step when it is closed, and a kill or a failure before that leaves the earlier export.
@Suite(.scratchDirectory)
struct KeyFileWriterTests {
    /// An export stopped before its close (a kill, a quit) leaves the earlier export whole; its own hidden file goes when it
    /// gives up.
    @Test func exportStoppedBeforeItsCloseLeavesTheEarlierFileWhole() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "export")
        let destination = folder.appending(path: "keys.txt", directoryHint: .notDirectory)
        try Data("the earlier export".utf8).write(to: destination)
        let writer = try KeyFileWriter(creating: destination)

        // Act
        try writer.append(Array("half of a new export".utf8))
        let duringTheExport = try Data(contentsOf: destination)
        let besideIt = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
        writer.discard()

        // Assert
        #expect(duringTheExport == Data("the earlier export".utf8))
        #expect(besideIt == [".keys.txt.fabric-partial", "keys.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) == ["keys.txt"])
        #expect(try Data(contentsOf: destination) == Data("the earlier export".utf8))
    }

    /// A closed export replaces the earlier one with exactly its own bytes.
    @Test func closedExportReplacesTheEarlierFile() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "export")
        let destination = folder.appending(path: "keys.txt", directoryHint: .notDirectory)
        try Data("the earlier export, longer than the new one".utf8).write(to: destination)
        let writer = try KeyFileWriter(creating: destination)

        // Act
        try writer.append(Array("the new ".utf8))
        try writer.append(Array("export".utf8))
        try writer.close()

        // Assert
        #expect(try Data(contentsOf: destination) == Data("the new export".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) == ["keys.txt"])
    }

    /// An export to a place nothing is at yet creates the file when it is closed.
    @Test func closedExportCreatesANewFile() throws {
        // Arrange
        let destination = try TestScratch.newFolder(named: "export").appending(path: "new.txt", directoryHint: .notDirectory)
        let writer = try KeyFileWriter(creating: destination)

        // Act
        try writer.append(Array("a first export".utf8))
        let beforeTheClose = FileManager.default.fileExists(atPath: destination.path(percentEncoded: false))
        try writer.close()

        // Assert
        #expect(!beforeTheClose)
        #expect(try Data(contentsOf: destination) == Data("a first export".utf8))
    }
}
