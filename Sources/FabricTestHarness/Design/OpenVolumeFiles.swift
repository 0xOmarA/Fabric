package import Foundation

/// The files this process holds open on a mounted volume, read with `lsof` (descriptors and memory mappings both).
///
/// A design scene whose data root is on a disk image (ES 1.13.5) must not detach the image while the app it composed
/// still holds its databases there: the app's stores close when their owners are released, a moment after the scene
/// ended, and a forced detach leaves those connections open on revoked files until then. SQLite keeps one lock table
/// per process, keyed by device and inode number, and the next image the process attaches gets the same device
/// number and, being created the same way, the same inode numbers; a store the next scene creates then finds the
/// earlier scene's locks and fails with `busy`. The scene therefore waits until this list is empty before it detaches.
///
/// ```swift
/// try await eventually("the app's files to close") { try OpenVolumeFiles.held(on: image.mountPoint).isEmpty }
/// ```
package enum OpenVolumeFiles {
    /// The paths of every file this process has open on the volume mounted at `volume`, in `lsof`'s order. Given a
    /// mount point, `lsof` lists the open files of the whole file system, and `-a -p` narrows them to this process.
    package static func held(on volume: URL) throws(HarnessFailure) -> [String] {
        let output = try BlockingCommand.run(
            "/usr/sbin/lsof",
            ["-n", "-P", "-w", "-a", "-p", "\(ProcessInfo.processInfo.processIdentifier)", "-F", "n", volume.path(percentEncoded: false)])
        /* lsof exits 1 when it lists nothing; anything else, or a 1 with output, is a failure of lsof itself. */
        switch output.status {
        case 0:
            return output.standardOutput.split(separator: "\n").filter { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
        case 1 where output.standardOutput.isEmpty:
            return []
        default:
            throw .diskImage(command: "lsof", reason: output.text)
        }
    }
}
