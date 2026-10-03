import Foundation
import Testing

import FabricTestHarness

/// Tests of the 64 MB APFS disk image used for disk-full scenarios.
struct DiskImageTests {
    /// Exhausting the volume makes the next write fail with "no space left"; releasing the ballast makes writes
    /// work again, and what was written before survives both.
    @Test func exhaustedImageRejectsWritesAndAcceptsThemAgainAfterRelease() async throws {
        // Arrange
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "disk-image")
        let image = try DiskImage.create(in: directory)
        defer { image.detach() }
        let keep = image.mountPoint.appending(path: "kept.bin")
        let payload = Data(repeating: 0xAB, count: 4096)
        try payload.write(to: keep)

        // Act
        let ballast = try image.exhaustSpace()
        let overflow = image.mountPoint.appending(path: "overflow.bin")
        let failure = Result { try Data(repeating: 1, count: 8 * 1024 * 1024).write(to: overflow) }
        try image.releaseSpace()
        try payload.write(to: image.mountPoint.appending(path: "after.bin"))

        // Assert
        #expect(ballast > 32 * 1024 * 1024 && ballast < DiskImage.defaultSize)
        #expect(throws: (any Error).self) { try failure.get() }
        #expect(try Data(contentsOf: keep) == payload)
        #expect(try Data(contentsOf: image.mountPoint.appending(path: "after.bin")) == payload)
    }

    /// Detaching unmounts the volume and removes the image file.
    @Test func detachedImageIsUnmountedAndItsFileRemoved() async throws {
        // Arrange
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "disk-image")
        let image = try DiskImage.create(in: directory)
        let marker = image.mountPoint.appending(path: "marker")
        try Data("x".utf8).write(to: marker)

        // Act
        image.detach()

        // Assert
        #expect(FileManager.default.fileExists(atPath: marker.path()) == false)
        #expect(FileManager.default.fileExists(atPath: image.imageFile.path()) == false)
    }
}
