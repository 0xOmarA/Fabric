@testable import FabricAppRole
import FabricMedia
import FabricPresentation
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Save to File… never loses the file it replaces (DESIGN.md C42): the fetched original is copied and marked beside the
/// destination and takes the earlier file's place in one step, so a copy that fails leaves the earlier file as it was,
/// and the file that replaces it carries the received-file mark.
@MainActor
@Suite(.scratchDirectory)
struct SavedMediaFileTests {
    /// The mark the tests write.
    static let mark = ReceivedFileMark(now: { Date(timeIntervalSince1970: 1_700_000_000) })

    /// A save whose fetched file is gone before the copy fails and keeps the file the person chose to replace, with
    /// nothing else left in its folder.
    @Test func failedCopyKeepsTheEarlierFile() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "save")
        let destination = folder.appending(path: "photo.png", directoryHint: .notDirectory)
        try Data("the earlier photo".utf8).write(to: destination)
        let gone = folder.appending(path: "gone.png", directoryHint: .notDirectory)
        let file = OpenedFile(kind: .image, title: "photo.png", plaintext: .cacheFile(gone))

        // Act
        #expect(throws: (any Error).self) { try MainWindowController.write(file, to: destination, marking: Self.mark) }

        // Assert
        #expect(try Data(contentsOf: destination) == Data("the earlier photo".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) == ["photo.png"])
    }

    /// A save over an earlier file replaces it with exactly the fetched bytes, marked as received, and leaves the fetched
    /// file where it was.
    @Test func saveReplacesTheEarlierFileWithTheMarkedBytes() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "save")
        let destination = folder.appending(path: "photo.png", directoryHint: .notDirectory)
        try Data("the earlier, longer photo".utf8).write(to: destination)
        let source = try TestScratch.newFolder(named: "cache").appending(path: "fetched", directoryHint: .notDirectory)
        try Data("the fetched photo".utf8).write(to: source)

        // Act
        try MainWindowController.write(OpenedFile(kind: .image, title: "photo.png", plaintext: .cacheFile(source)), to: destination, marking: Self.mark)

        // Assert
        #expect(try Data(contentsOf: destination) == Data("the fetched photo".utf8))
        #expect(try Data(contentsOf: source) == Data("the fetched photo".utf8))
        #expect(ReceivedFileSafetyCompositionTests.quarantineAgent(of: destination) == ReceivedFileMark.agentName)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) == ["photo.png"])
    }
}
