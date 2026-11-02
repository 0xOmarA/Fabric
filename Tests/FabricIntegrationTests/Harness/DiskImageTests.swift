import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

import FabricTestHarness

/// Tests of the APFS disk image used for disk-full scenarios (ES 1.13.5).
@Suite(.scratchDirectory)
struct DiskImageTests {
    /// One image's whole life: a clone of the process's formatted template mounts; exhausting the volume makes the next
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
}
