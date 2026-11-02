import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricTestHarness

/// Tests of the APFS disk image used for disk-full scenarios and of the machine's cache of formatted images it clones
/// (ES 1.13.5).
@Suite(.scratchDirectory)
struct DiskImageTests {
    /// One image's whole life: a clone of the machine's formatted template mounts; exhausting the volume makes the next
    /// write fail with "no space left" after a ballast of more than half the volume; releasing the ballast makes writes
    /// work again, and what was written before survives both; detaching unmounts the volume (a file on it is no longer
    /// there) and removes the image file. The image lives in a scratch folder of the test, so nothing waits for the
    /// shared pool.
    @Test func clonedImageFillsUpRecoversAndLeavesNothingOnceDetached() async throws {
        // Arrange
        let size = 16 * 1024 * 1024
        let image = try DiskImage.create(in: try TestScratch.newFolder(named: "disk-image"), size: size)
        defer { image.detach() }
        let keep = image.mountPoint.appending(path: "kept.bin")
        let payload = Data(repeating: 0xAB, count: 4096)
        try payload.write(to: keep)

        // Act
        let ballast = try image.exhaustSpace()
        let overflow = image.mountPoint.appending(path: "overflow.bin")
        let failure = Result { try Data(repeating: 1, count: 8 * 1024 * 1024).write(to: overflow) }
        try image.releaseSpace()
        let after = image.mountPoint.appending(path: "after.bin")
        try payload.write(to: after)
        let kept = try Data(contentsOf: keep)
        let written = try Data(contentsOf: after)
        image.detach()

        // Assert
        #expect(ballast > size / 2 && ballast < size)
        #expect(throws: (any Error).self) { try failure.get() }
        #expect(kept == payload)
        #expect(written == payload)
        #expect(FileManager.default.fileExists(atPath: keep.path(percentEncoded: false)) == false)
        #expect(FileManager.default.fileExists(atPath: image.imageFile.path(percentEncoded: false)) == false)
    }

    /// A size is formatted once per machine: the first request formats an image under a name of its own and
    /// publishes it into the cache, a later request (another run's) gets the published image without formatting, and
    /// nothing else is left in the cache's folder.
    @Test func diskTemplateIsFormattedOnceAndReusedFromTheCache() throws {
        // Arrange
        let cache = try TestScratch.newFolder(named: "cache")
        var formatted: [URL] = []
        let format = { (_: [String], file: URL) throws(HarnessFailure) in
            formatted.append(file)
            _ = FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data("image".utf8))
        }

        // Act
        let first = try DiskImageTemplates.published(megabytes: 16, in: cache, format: format)
        let second = try DiskImageTemplates.published(megabytes: 16, in: cache, format: format)

        // Assert
        let folder = cache.appending(path: "disk-images", directoryHint: .isDirectory)
        #expect(formatted.count == 1)
        #expect(formatted.first?.deletingLastPathComponent().path(percentEncoded: false) == folder.path(percentEncoded: false))
        #expect(formatted.first?.lastPathComponent != first.lastPathComponent)
        #expect(second == first)
        #expect(try Data(contentsOf: first) == Data("image".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) == [first.lastPathComponent])
    }

    /// When another process publishes the size while this one formats it, the published image is kept and this
    /// process's own image is discarded.
    @Test func diskTemplatePublishedMeanwhileElsewhereIsKeptAndTheOwnImageDiscarded() throws {
        // Arrange
        let name = try DiskImageTemplates.published(megabytes: 16, in: try TestScratch.newFolder(named: "probe")) { (_: [String], file: URL) throws(HarnessFailure) in
            _ = FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data())
        }.lastPathComponent
        let cache = try TestScratch.newFolder(named: "cache")

        // Act
        let published = try DiskImageTemplates.published(megabytes: 16, in: cache) { (_: [String], file: URL) throws(HarnessFailure) in
            _ = FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data("mine".utf8))
            let theirs = file.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
            _ = FileManager.default.createFile(atPath: theirs.path(percentEncoded: false), contents: Data("theirs".utf8))
        }

        // Assert
        #expect(published.lastPathComponent == name)
        #expect(try Data(contentsOf: published) == Data("theirs".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: published.deletingLastPathComponent().path(percentEncoded: false)) == [name])
    }

    /// A format that fails leaves nothing in the cache, so the next request formats again and publishes.
    @Test func failedDiskTemplateFormatLeavesNothingAndTheNextRequestFormatsAgain() throws {
        // Arrange
        let cache = try TestScratch.newFolder(named: "cache")
        let folder = cache.appending(path: "disk-images", directoryHint: .isDirectory)

        // Act
        let failure = #expect(throws: HarnessFailure.self) {
            try DiskImageTemplates.published(megabytes: 16, in: cache) { (_: [String], file: URL) throws(HarnessFailure) in
                _ = FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data("half".utf8))
                throw .diskImage(command: "diskutil image", reason: "no space")
            }
        }
        let leftAfterFailure = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        let published = try DiskImageTemplates.published(megabytes: 16, in: cache) { (_: [String], file: URL) throws(HarnessFailure) in
            _ = FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data("image".utf8))
        }

        // Assert
        #expect(failure == .diskImage(command: "diskutil image", reason: "no space"))
        #expect(leftAfterFailure.isEmpty)
        #expect(try Data(contentsOf: published) == Data("image".utf8))
    }
}
