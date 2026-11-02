package import Foundation
internal import Synchronization

/// A small APFS volume for disk-full tests, created and mounted through `hdiutil` without root (ES 1.13.5).
///
/// Storage tests put an account directory on the volume and then exhaust it: `diskFull` must keep every byte
/// already committed (BB-A10), the composer must keep its text when the inbox cannot write (C54). The image
/// is 64 MB by default, mounted `-nobrowse` so Finder never shows it, and `detach` unmounts it by force.
///
/// Formatting an APFS image takes `hdiutil` about a second, so each size is formatted once per test process
/// (`DiskImageTemplates`) and every image is a `clonefile(2)` copy of that template, which only needs attaching.
///
/// ```swift
/// let image = try await DiskImage.create(in: scratch)
/// let written = try image.exhaustSpace()
/// await image.detach()
/// ```
package struct DiskImage: Sendable {
    /// The mounted volume's root; put files here.
    package let mountPoint: URL
    /// The image file backing the volume.
    package let imageFile: URL

    /// The default size, 64 MB.
    package static let defaultSize = 64 * 1024 * 1024

    /// The file `exhaustSpace` fills the volume with.
    private var ballast: URL {
        mountPoint.appending(path: ".ballast", directoryHint: .notDirectory)
    }

    /// Creates a `size`-byte APFS image under `directory`, a clone of the process's formatted template of that size,
    /// and mounts it there.
    package static func create(in directory: URL, size: Int = defaultSize) throws(HarnessFailure) -> DiskImage {
        let image = directory.appending(path: "volume.dmg", directoryHint: .notDirectory)
        let mount = directory.appending(path: "volume", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "create mount point", path: mount.path(), reason: "\(error)")
        }
        try TemplateBuilder.clone(try DiskImageTemplates.template(megabytes: size / (1024 * 1024)), to: image)
        try hdiutil(["attach", "-nobrowse", "-noverify", "-mountpoint", mount.path(), "-quiet", image.path()])
        return DiskImage(mountPoint: mount, imageFile: image)
    }

    /// Fills the volume until the next write fails with "no space left on device" and returns how many bytes
    /// the ballast file holds. Writes of the code under test then fail the way they do on a full disk.
    @discardableResult
    package func exhaustSpace() throws(HarnessFailure) -> Int {
        guard FileManager.default.createFile(atPath: ballast.path(), contents: nil) else {
            throw .diskImage(command: "create ballast", reason: "createFile failed at \(ballast.path())")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: ballast)
        } catch {
            /* FileHandle only throws Cocoa errors; their text is the reason. */
            throw .diskImage(command: "open ballast", reason: "\(error)")
        }
        defer { try? handle.close() }
        let chunk = Data(count: 256 * 1024)
        var written = 0
        while true {
            do {
                try handle.write(contentsOf: chunk)
                written += chunk.count
            } catch {
                /* The first failed write is the full disk this method exists to reach. */
                return written
            }
        }
    }

    /// Deletes the ballast, so writes succeed again.
    package func releaseSpace() throws(HarnessFailure) {
        do {
            try FileManager.default.removeItem(at: ballast)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .diskImage(command: "remove ballast", reason: "\(error)")
        }
    }

    /// Unmounts the volume by force and deletes the image file.
    package func detach() {
        _ = try? Self.hdiutil(["detach", "-force", "-quiet", mountPoint.path()])
        try? FileManager.default.removeItem(at: imageFile)
    }

    /// Runs `hdiutil`, turning a non-zero status into a failure that carries its output.
    fileprivate static func hdiutil(_ arguments: [String]) throws(HarnessFailure) {
        let output = try BlockingCommand.run("/usr/bin/hdiutil", arguments)
        guard output.status == 0 else {
            throw .diskImage(command: "hdiutil \(arguments.first ?? "")", reason: output.text)
        }
    }
}

/// The formatted, never attached APFS images of this test process, one per size, which `DiskImage.create` clones.
///
/// The first request of a size formats it with `hdiutil create` in a folder of this process below the run folder; the
/// lock is held meanwhile, so concurrent requests of a size wait for that one format instead of formatting again. A
/// failed format is not remembered, so the next request tries again. The folder goes with the run folder.
enum DiskImageTemplates {
    /// The template of each size, in megabytes.
    private static let templates = Mutex<[Int: URL]>([:])

    /// The template of `megabytes`, formatted now when this process has none yet.
    static func template(megabytes: Int) throws(HarnessFailure) -> URL {
        try templates.withLock { templates throws(HarnessFailure) -> URL in
            if let existing = templates[megabytes] {
                return existing
            }
            let folder = try HarnessEnvironment.current.runDirectory().appending(
                path: "disk-templates-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                /* FileManager throws Cocoa errors; their text is the reason. */
                throw .fileSystem(operation: "create disk template folder", path: folder.path(), reason: "\(error)")
            }
            let template = folder.appending(path: "\(megabytes)m.dmg", directoryHint: .notDirectory)
            try? FileManager.default.removeItem(at: template)
            try DiskImage.hdiutil(["create", "-size", "\(megabytes)m", "-fs", "APFS", "-volname", "FabricDisk", "-quiet", template.path()])
            templates[megabytes] = template
            return template
        }
    }
}
