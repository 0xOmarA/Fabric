package import Foundation
internal import Synchronization

/// A small APFS volume for disk-full tests, created through `diskutil` and mounted through `hdiutil` without root
/// (ES 1.13.5).
///
/// Storage tests put an account directory on the volume and then exhaust it: `diskFull` must keep every byte
/// already committed (BB-A10), the composer must keep its text when the inbox cannot write (C54). The image
/// is 64 MB by default, mounted `-nobrowse` so Finder never shows it, and `detach` unmounts it by force.
///
/// Each size is formatted once per machine (`DiskImageTemplates`) and every image is a `clonefile(2)` copy of that
/// template, so an image costs one `hdiutil` run to attach and one to detach. Formatting is the slowest step:
/// `hdiutil create` never returned in less than a second (1.02 s, or 2.04 s, whatever the size or layout), and
/// `diskutil image create blank`, which the templates use, took 0.46 to 0.99 s. Attaching and detaching took 0.2 to
/// 0.4 s each on the same machine, with outliers of several seconds while other processes used the system's disk
/// daemons, so their time follows the machine's load, not the image.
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

    /// Creates a `size`-byte APFS image under `directory`, a clone of the machine's formatted template of that size,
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

    /// Unmounts the volume by force, unless it is no longer mounted, and deletes the image file. A second call (a
    /// test's deferred cleanup after its own detach) runs no `hdiutil` of its own.
    package func detach() {
        if isMounted {
            _ = try? Self.hdiutil(["detach", "-force", "-quiet", mountPoint.path()])
        }
        try? FileManager.default.removeItem(at: imageFile)
    }

    /// Whether the mount point is the root of a mounted volume, read fresh from the file system.
    private var isMounted: Bool {
        var fresh = mountPoint
        fresh.removeAllCachedResourceValues()
        return (try? fresh.resourceValues(forKeys: [.isVolumeKey]).isVolume) == true
    }

    /// Runs `hdiutil`, turning a non-zero status into a failure that carries its output.
    fileprivate static func hdiutil(_ arguments: [String]) throws(HarnessFailure) {
        try run("/usr/bin/hdiutil", arguments)
    }

    /// Runs the disk tool `executable`, turning a non-zero status into a failure that names the tool and its
    /// subcommand and carries its output.
    fileprivate static func run(_ executable: String, _ arguments: [String]) throws(HarnessFailure) {
        let output = try BlockingCommand.run(executable, arguments)
        guard output.status == 0 else {
            throw .diskImage(command: "\(URL(filePath: executable).lastPathComponent) \(arguments.first ?? "")", reason: output.text)
        }
    }
}

/// The formatted, never attached APFS images of this machine, one per size, which `DiskImage.create` clones.
///
/// The first request of a size on this machine formats it with `diskutil image create blank` (a raw image holding one
/// APFS volume, which `hdiutil` attaches) into the machine's cache (`HarnessEnvironment.cacheDirectory`,
/// `disk-images/<digest>-<megabytes>m.dmg`), where the digest names the format's arguments and the macOS version, so
/// every later run only clones it. The image is formatted under a name of its own and published by renaming it into
/// place, so a reader never sees half an image; two processes that format at once both end with the published one
/// (the second discards its own). Within a process the lock is held meanwhile, so concurrent requests of a size wait
/// for that one format instead of formatting again; a failed format is not remembered, so the next request tries
/// again. A published image is never attached or written again.
enum DiskImageTemplates {
    /// The template of each size, in megabytes.
    private static let templates = Mutex<[Int: URL]>([:])

    /// The template of `megabytes`, formatted now when this machine has none yet.
    static func template(megabytes: Int) throws(HarnessFailure) -> URL {
        try templates.withLock { templates throws(HarnessFailure) -> URL in
            if let existing = templates[megabytes] {
                return existing
            }
            let template = try published(megabytes: megabytes, in: HarnessEnvironment.current.cacheDirectory, format: formatWithDiskutil)
            templates[megabytes] = template
            return template
        }
    }

    /// The published template of `megabytes` in the cache folder `cache`, formatted by `format` (which writes an image of
    /// the options it is given to the file it is given) and published now when there is none.
    static func published(
        megabytes: Int, in cache: URL, format: (_ options: [String], _ file: URL) throws(HarnessFailure) -> Void
    ) throws(HarnessFailure) -> URL {
        let folder = cache.appending(path: "disk-images", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "create disk template folder", path: folder.path(), reason: "\(error)")
        }
        let options = formatOptions(bytes: megabytes << 20)
        let digest = MachineCache.digest(of: options + [ProcessInfo.processInfo.operatingSystemVersionString])
        let template = folder.appending(path: "\(digest)-\(megabytes)m.dmg", directoryHint: .notDirectory)
        if FileManager.default.fileExists(atPath: template.path(percentEncoded: false)) {
            return template
        }
        let partial = folder.appending(
            path: ".partial-\(UUID().uuidString.lowercased())-\(megabytes)m.dmg", directoryHint: .notDirectory)
        do throws(HarnessFailure) {
            try format(options, partial)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        do {
            try FileManager.default.moveItem(at: partial, to: template)
        } catch {
            /* Another process published the template first: keep that one. */
            try? FileManager.default.removeItem(at: partial)
            guard FileManager.default.fileExists(atPath: template.path(percentEncoded: false)) else {
                throw .fileSystem(operation: "publish the disk template", path: template.path(), reason: "\(error)")
            }
        }
        return template
    }

    /// Formats `file` as a raw image of `options` with `diskutil image create blank`.
    static func formatWithDiskutil(options: [String], file: URL) throws(HarnessFailure) {
        try DiskImage.run("/usr/sbin/diskutil", ["image", "create", "blank"] + options + [file.path()])
    }

    /// The options of `diskutil image create blank` for a template of `bytes`: one APFS volume named `FabricDisk`.
    private static func formatOptions(bytes: Int) -> [String] {
        ["--fs", "APFS", "--size", "\(bytes)", "--volumeName", "FabricDisk"]
    }
}
