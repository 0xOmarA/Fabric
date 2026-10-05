import FabricTestScratch
import Foundation

/// A small APFS disk image mounted for a test, so a store can run out of space for real (DC 20.3).
struct DiskImage {
    /// Where the volume is mounted.
    let mountPoint: URL
    /// The image file.
    private let image: URL

    /// Creates and mounts a blank image of `megabytes`.
    static func mount(megabytes: Int) throws -> DiskImage {
        let folder = try TestScratch.newFolder(named: "store")
        let image = folder.appending(path: "volume.dmg")
        let mountPoint = folder.appending(path: "mnt")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try run([
            "create", "-size", "\(megabytes)m", "-fs", "APFS", "-volname", "FabricStoreTest", "-o",
            image.path(percentEncoded: false),
        ])
        try run(["attach", "-nobrowse", "-mountpoint", mountPoint.path(percentEncoded: false), image.path(percentEncoded: false)])
        return DiskImage(mountPoint: mountPoint, image: image)
    }

    /// Fills the volume with a filler file until a write fails for lack of space; returns the filler.
    func fill() throws -> URL {
        let filler = mountPoint.appending(path: "filler.bin")
        FileManager.default.createFile(atPath: filler.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: filler)
        defer { try? handle.close() }
        let chunk = Data(repeating: 0xA5, count: 256 * 1024)
        let small = Data(repeating: 0xA5, count: 4 * 1024)
        while (try? handle.write(contentsOf: chunk)) != nil {}
        while (try? handle.write(contentsOf: small)) != nil {}
        return filler
    }

    /// Detaches the volume.
    func detach() {
        try? Self.run(["detach", mountPoint.path(percentEncoded: false), "-force"])
    }

    /// Runs `hdiutil` with `arguments`.
    private static func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DiskImageError.hdiutilFailed(arguments.first ?? "", status: process.terminationStatus)
        }
    }
}

/// Why a disk image could not be used.
enum DiskImageError: Error {
    /// `hdiutil` exited with a failure.
    case hdiutilFailed(String, status: Int32)
}
