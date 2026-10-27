import FabricTestHarness
import FabricTestScratch
import Foundation
import Synchronization

/// The disk images of disk-image design scenes (row 19's disk-full tier), which outlive their scene when the app it
/// composed still holds files on them.
///
/// The app's stores close when their owners are released, and an account's store can stay open for a while after the
/// app quit and its window, composition and scene are gone (its connections belong to the account's runtime, not to
/// the window). Detaching the image by force then would leave those connections open on revoked files, and SQLite
/// keeps one lock table per process, keyed by device and inode number: the next image the process attaches gets the
/// detached image's device number and, being created the same way, the same inode numbers, so the next scene's new
/// store finds the old locks and fails with `busy`. An image with files still open (`OpenVolumeFiles`) therefore
/// stays attached, keeping its device number from every later image, and is detached by the first later `release`
/// that finds its files closed, or when the process exits. The images live in the process's scratch folder rather
/// than in a test's scope folder, since one may outlive the test that made it; the exit hook runs before the
/// scratch facility deletes that folder, because it is registered after it.
enum DesignDiskImages {
    /// The released images whose files were still open when they were released, in release order.
    private static let pending = Mutex<[DiskImage]>([])
    /// Registers the exit hook once, the first time an image is kept attached.
    private static let exitHook: Void = {
        _ = atexit { DesignDiskImages.detachEveryPendingImage() }
    }()

    /// Creates and attaches a new 64 MB image in a folder of its own under the process's scratch folder.
    static func create() throws -> DiskImage {
        let folder = try TestScratch.processFolder().appending(path: "design-disk-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            /* FileManager throws Cocoa errors; their text is the reason. */
            throw HarnessFailure.fileSystem(operation: "create design disk folder", path: folder.path(percentEncoded: false), reason: "\(error)")
        }
        return try DiskImage.create(in: folder)
    }

    /// Detaches every earlier image whose files have closed since, then detaches `image` when this process holds no
    /// file on it, and otherwise keeps it attached for a later release or the process's exit.
    static func release(_ image: DiskImage) throws(HarnessFailure) {
        let earlier = pending.withLock { images in
            let all = images
            images.removeAll()
            return all
        }
        var stillOpen: [DiskImage] = []
        for candidate in earlier + [image] {
            if try OpenVolumeFiles.held(on: candidate.mountPoint).isEmpty {
                candidate.detach()
            } else {
                stillOpen.append(candidate)
            }
        }
        guard !stillOpen.isEmpty else {
            return
        }
        _ = exitHook
        pending.withLock { $0.append(contentsOf: stillOpen) }
    }

    /// Detaches every image still kept attached, by force: the process is exiting, so nothing opens a store on a
    /// later image any more.
    private static func detachEveryPendingImage() {
        let images = pending.withLock { images in
            let all = images
            images.removeAll()
            return all
        }
        images.forEach { $0.detach() }
    }
}
