internal import Darwin
internal import Foundation

/// Mount adapters expose one directory and always detach it, including when validation or copying throws.
protocol UpdateImageMounting: Sendable {
    func withMountedApp<T: Sendable>(_ image: URL, use: @Sendable (URL) throws -> T) async throws -> T
}

struct UpdateStaging: Sendable {
    private static let reserve: Int64 = 100 * 1_024 * 1_024
    let installation: UpdateInstallation
    let images: any UpdateImageMounting
    let validator: any UpdateBundleValidating

    func stage(_ offer: UpdateOffer, image: URL) async throws -> UUID {
        guard try UpdateDownload.verify(image, identity: offer.identity) else { throw UpdateProblem.invalidDownload }
        let id = try installation.userStage()
        do {
            try await images.withMountedApp(image) { source in
                let old = try validator.validate(installation.target)
                let space = try Self.bundleBytes(source)
                let candidate = try validator.validate(source)
                guard candidate.version == offer.version, candidate.version > old.version, candidate.build > old.build,
                      candidate.stamp != old.stamp else { throw UpdateProblem.couldNotVerify }
                let available = try Self.available(at: installation.stageDirectory(id))
                guard space <= available - Self.reserve else { throw UpdateProblem.insufficientSpace }
                try FileManager.default.copyItem(at: source, to: installation.stagedApp(id))
                let staged = installation.stagedApp(id)
                _ = try Self.bundleBytes(staged)
                guard try validator.validate(staged) == candidate else { throw UpdateProblem.couldNotVerify }
                try UpdateFiles.synchronize(installation.stageDirectory(id))
            }
            return id
        } catch {
            try? FileManager.default.removeItem(at: installation.stageDirectory(id))
            throw error
        }
    }

    func requireDownloadSpace(bytes: Int64, at directory: URL) throws {
        guard try Self.available(at: directory) - Self.reserve >= bytes else { throw UpdateProblem.insufficientSpace }
    }

    private static func available(at directory: URL) throws -> Int64 {
        let values = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        guard let available = values.volumeAvailableCapacity else { throw UpdateProblem.insufficientSpace }
        return Int64(available)
    }

    /// Framework symlinks may stay only when their resolved targets are inside the app. Reject special files.
    private static func bundleBytes(_ root: URL) throws -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]
        let base = root.resolvingSymlinksInPath().path + "/"
        let rootValues = try root.resourceValues(forKeys: keys)
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true,
              let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                            errorHandler: { _, _ in false }) else { throw UpdateProblem.invalidDownload }
        var total: Int64 = 0
        while let entry = entries.nextObject() as? URL {
            try Task.checkCancellation()
            let values = try entry.resourceValues(forKeys: keys)
            if values.isSymbolicLink == true {
                guard entry.resolvingSymlinksInPath().path.hasPrefix(base) else { throw UpdateProblem.invalidDownload }
                entries.skipDescendants()
            } else if values.isRegularFile == true, let bytes = values.fileSize, bytes >= 0 {
                let (size, overflow) = total.addingReportingOverflow(Int64(bytes))
                guard !overflow else { throw UpdateProblem.insufficientSpace }
                total = size
            } else if values.isDirectory != true {
                throw UpdateProblem.invalidDownload
            }
        }
        return total
    }
}

/// Standard macOS read-only attachment. The app path is derived from a single validated mount under the private cache.
struct UpdateDiskImages: UpdateImageMounting {
    func withMountedApp<T: Sendable>(_ image: URL, use: @Sendable (URL) throws -> T) async throws -> T {
        let work = image.deletingLastPathComponent().appending(path: "mount-\(UUID().uuidString)")
        try UpdateFiles.makePrivateDirectory(work)
        let mount = work.appending(path: "volume")
        try UpdateFiles.makePrivateDirectory(mount)
        let result = try await DiskImageCommand.run(
            ["attach", image.path, "-readonly", "-nobrowse", "-noautoopen", "-verify", "-mountpoint", mount.path, "-plist"],
            in: work)
        let entities = try? PropertyListDecoder().decode(Entities.self, from: result.output)
        let volumes = entities?.systemEntities.filter { $0.mountPoint != nil } ?? []
        let attached = mountIsAttached(mount)
        guard result.status == 0 || attached else {
            try? FileManager.default.removeItem(at: work)
            throw UpdateProblem.invalidDownload
        }
        let outcome: Result<T, any Error> = Result {
            guard result.status == 0, attached, volumes.count == 1, let volume = volumes.first,
                  volume.mountPoint.map({ URL(filePath: $0).resolvingSymlinksInPath().path }) == mount.resolvingSymlinksInPath().path else {
                throw UpdateProblem.invalidDownload
            }
            var status = statfs()
            guard unsafe statfs(mount.path, &status) == 0, status.f_flags & UInt32(MNT_RDONLY) != 0 else {
                throw UpdateProblem.invalidDownload
            }
            let apps = try FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "app" }
            guard apps.count == 1, let app = apps.first, app.lastPathComponent == "Fabric.app" else {
                throw UpdateProblem.invalidDownload
            }
            return try use(app)
        }
        // Always detach by the unique mount we requested, even when the attach result cannot be decoded.
        if attached {
            let detached = try await DiskImageCommand.run(["detach", mount.path], in: work)
            guard detached.status == 0, !mountIsAttached(mount) else { throw UpdateProblem.needsRepair }
        }
        try? FileManager.default.removeItem(at: work)
        return try outcome.get()
    }

    private func mountIsAttached(_ mount: URL) -> Bool {
        var mountInfo = stat()
        var parentInfo = stat()
        guard unsafe lstat(mount.path, &mountInfo) == 0,
              unsafe lstat(mount.deletingLastPathComponent().path, &parentInfo) == 0 else { return false }
        return mountInfo.st_dev != parentInfo.st_dev
    }

    private struct Entities: Decodable {
        let systemEntities: [Volume]
        enum CodingKeys: String, CodingKey { case systemEntities = "system-entities" }
    }

    private struct Volume: Decodable {
        let mountPoint: String?
        enum CodingKeys: String, CodingKey { case mountPoint = "mount-point" }
    }
}

private enum DiskImageCommand {
    struct Result: Sendable {
        let status: Int32
        let output: Data
    }

    static func run(_ arguments: [String], in directory: URL) async throws -> Result {
        let process = Process()
        let output = directory.appending(path: "output-\(UUID().uuidString)")
        let descriptor = unsafe open(output.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw UpdateProblem.insufficientSpace }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? FileManager.default.removeItem(at: output) }
        process.executableURL = URL(filePath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = file
        process.standardError = FileHandle.nullDevice
        let status = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { done in continuation.resume(returning: done.terminationStatus) }
            do { try process.run() }
            catch { continuation.resume(throwing: error) }
        }
        try file.seek(toOffset: 0)
        let bytes = try file.read(upToCount: 65_537) ?? Data()
        guard bytes.count <= 65_536 else { throw UpdateProblem.invalidDownload }
        return Result(status: status, output: bytes)
    }
}
