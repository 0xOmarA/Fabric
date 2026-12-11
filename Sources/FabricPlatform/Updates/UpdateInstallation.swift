internal import Darwin
internal import Foundation

struct UpdateBundle: Codable, Equatable, Sendable {
    let stamp: String
    let version: UpdateVersion
    let build: UInt64
}

/// An installer uses the same validator for the mounted, staged, installed, and rollback copies.
protocol UpdateBundleValidating: Sendable {
    func validate(_ bundle: URL) throws -> UpdateBundle
}

package enum UpdateWindowIntent: String, Codable, Sendable {
    case visible
    case hidden
    case windowless
    case quit
}

struct UpdateResumeIntent: Codable, Equatable, Sendable {
    let window: UpdateWindowIntent
    let workerWasAuthorized: Bool
}

struct UpdateRuntimeState: Equatable, Sendable {
    let guiRunning: Bool
    let systemIdle: Duration
    let workerSafeFor: Duration
    let callActive: Bool
    let canCheckpoint: Bool
    let insufficientPower: Bool
    let lowPowerMode: Bool

    func blocker(manual: Bool) -> UpdateWait? {
        if callActive { return .call }
        if !canCheckpoint { return .finishingWork }
        if insufficientPower || (lowPowerMode && !manual) { return .power }
        if manual { return nil }
        if guiRunning ? systemIdle < .seconds(600) : workerSafeFor < .seconds(60) { return .activeSession }
        return nil
    }
}

struct UpdatePreparation: Sendable {
    let intent: UpdateResumeIntent
    let runningRoles: Set<UpdateRole>
}

struct UpdateDrainAck: Sendable {
    let transaction: UUID
    let role: UpdateRole
    let stamp: String
    let checkpointed: Bool
}

/// The runtime owns the application’s orderly quit, worker drain, window restoration and heartbeat checks.
protocol UpdateRuntime: Sendable {
    func state() async -> UpdateRuntimeState
    func prepare(_ transaction: UUID) async throws -> UpdatePreparation
    func drain(_ transaction: UUID) async throws -> [UpdateDrainAck]
    func readyToExchange(_ transaction: UUID, manual: Bool) async -> Bool
    func resume(_ intent: UpdateResumeIntent, expecting stamp: String) async throws
}

struct UpdateNode: Codable, Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let owner: UInt32

    init(directory: URL) throws {
        var info = stat()
        guard unsafe lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw UpdateProblem.protectedLocation
        }
        device = info.st_dev
        inode = info.st_ino
        owner = info.st_uid
    }
}

/// One installation, with a permanent reader lock and a separate coordinator lock. Callers can inject an isolated
/// location and validator for local rehearsals. No application entry point accepts a replacement path from arguments.
struct UpdateInstallation: Sendable {
    let target: URL
    let control: URL
    private let parent: URL
    private let parentIdentity: UpdateNode
    private let controlIdentity: UpdateNode
    private let readerIdentity: FileIdentity
    private let mayCoordinate: Bool

    init(target: URL, allowedParent: URL, mayCoordinate: Bool = true) throws {
        self.mayCoordinate = mayCoordinate
        parent = allowedParent.standardizedFileURL.resolvingSymlinksInPath()
        self.target = parent.appending(path: "Fabric.app", directoryHint: .isDirectory)
        guard target.standardizedFileURL.path == self.target.path else { throw UpdateProblem.protectedLocation }
        parentIdentity = try UpdateNode(directory: parent)
        let installed = try UpdateNode(directory: self.target)
        guard installed.device == parentIdentity.device else { throw UpdateProblem.protectedLocation }
        control = parent.appending(path: ".Fabric.Update")
        let lock = control.appending(path: "runtime.lock")
        if mayCoordinate {
            guard unsafe access(parent.path, W_OK | X_OK) == 0, installed.owner == geteuid(),
                  Self.supportsLocalExchange(parent) else { throw UpdateProblem.protectedLocation }
            if unsafe mkdir(control.path, 0o755) != 0, errno != EEXIST {
                throw UpdateProblem.protectedLocation
            }
            let created = try UpdateNode(directory: control)
            guard created.owner == installed.owner, created.device == installed.device else { throw UpdateProblem.protectedLocation }
            _ = try Self.setupLock(lock)
        }
        controlIdentity = try UpdateNode(directory: control)
        readerIdentity = try FileIdentity(file: lock)
        guard controlIdentity.device == installed.device, controlIdentity.owner == installed.owner,
              readerIdentity.owner == installed.owner else { throw UpdateProblem.protectedLocation }
        try validateDirectories()
    }

    var journalFile: URL { control.appending(path: "transaction.json") }
    private var runtimeLock: URL { control.appending(path: "runtime.lock") }
    private var coordinatorLock: URL { control.appending(path: "coordinator.lock") }

    /// The candidate directory is owner-only on the target volume. Its name derives from the journal ID.
    func stageDirectory(_ id: UUID) -> URL {
        control.appending(path: id.uuidString)
    }

    func stagedApp(_ id: UUID) -> URL {
        stageDirectory(id).appending(path: "Fabric.app")
    }

    func userStage() throws -> UUID {
        guard mayCoordinate else { throw UpdateProblem.protectedLocation }
        try validateDirectories()
        try verifySwapSupport()
        let id = UUID()
        try UpdateFiles.makePrivateDirectory(stageDirectory(id))
        return id
    }

    func journal() throws -> UpdateInstallJournal? {
        try validateDirectories()
        let journal = try UpdateFiles.read(journalFile, as: UpdateInstallJournal.self, limit: 32_768)
        guard journal == nil || journal?.format == 1 else { throw UpdateProblem.needsRepair }
        return journal
    }

    func save(_ journal: UpdateInstallJournal) throws {
        guard mayCoordinate else { throw UpdateProblem.protectedLocation }
        try validateDirectories()
        try UpdateFiles.write(journal, to: journalFile, permissions: 0o644)
    }

    func saveIntent(_ intent: UpdateResumeIntent, for id: UUID) throws {
        guard mayCoordinate else { throw UpdateProblem.protectedLocation }
        try UpdateFiles.write(intent, to: stageDirectory(id).appending(path: "resume.json"))
    }

    func intent(for id: UUID) throws -> UpdateResumeIntent {
        guard mayCoordinate,
              let intent = try UpdateFiles.read(stageDirectory(id).appending(path: "resume.json"), as: UpdateResumeIntent.self, limit: 4096)
        else { throw UpdateProblem.needsRepair }
        return intent
    }

    func coordinate() throws -> UpdateFileLock? {
        guard mayCoordinate else { throw UpdateProblem.protectedLocation }
        try validateDirectories()
        return try UpdateFileLock.take(coordinatorLock, mode: .writing, wait: false)
    }

    /// Launchers hold this lease before opening stores. A second journal read closes the publish/acquire race.
    func admit(stamp: String, diskMatches: () -> Bool = { false }) throws -> UpdateFileLock? {
        try validateDirectories()
        guard try permitsData(stamp: stamp, diskMatches: diskMatches),
              let lock = try UpdateFileLock.take(runtimeLock, mode: .reading, wait: false, sharedInode: true),
              try permitsData(stamp: stamp, diskMatches: diskMatches) else { return nil }
        return lock
    }

    private func permitsData(stamp: String, diskMatches: () -> Bool) throws -> Bool {
        guard let journal = try journal() else { return true }
        switch journal.phase {
        case .draining, .prepared, .exchanged, .rollingBack, .repair:
            return false
        case .dataMayOpen:
            return journal.new.stamp == stamp
        case .finished:
            return journal.new.stamp == stamp || diskMatches()
        case .aborted:
            return journal.old.stamp == stamp || diskMatches()
        }
    }

    func exclusive() throws -> UpdateFileLock? {
        guard mayCoordinate else { throw UpdateProblem.protectedLocation }
        try validateDirectories()
        return try UpdateFileLock.take(runtimeLock, mode: .writing, wait: false, sharedInode: true)
    }

    /// Both names are resolved relative to validated directory handles. The old bundle moves to the staged path.
    func exchange(_ journal: UpdateInstallJournal, forward: Bool) throws {
        guard mayCoordinate else { throw UpdateProblem.protectedLocation }
        try validateDirectories()
        let parentFD = unsafe open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard parentFD >= 0 else { throw UpdateProblem.protectedLocation }
        defer { _ = close(parentFD) }
        let staged = stageDirectory(journal.id)
        let stageFD = unsafe open(staged.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard stageFD >= 0 else { throw UpdateProblem.needsRepair }
        defer { _ = close(stageFD) }
        try check(parentFD, identity: parentIdentity)
        try check(stageFD, identity: journal.stageDirectory, ownerOnly: true)
        try checkBundle(parentFD, expected: forward ? journal.oldNode : journal.newNode)
        try checkBundle(stageFD, expected: forward ? journal.newNode : journal.oldNode)
        let result = unsafe renameatx_np(parentFD, "Fabric.app", stageFD, "Fabric.app", UInt32(RENAME_SWAP))
        guard result == 0 else {
            if errno == ENOTSUP || errno == EXDEV || errno == EACCES || errno == EPERM { throw UpdateProblem.protectedLocation }
            throw UpdateProblem.needsRepair
        }
        guard fsync(parentFD) == 0, fsync(stageFD) == 0 else { throw UpdateProblem.needsRepair }
    }

    private func checkBundle(_ descriptor: Int32, expected: UpdateNode) throws {
        let child = unsafe openat(descriptor, "Fabric.app", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard child >= 0 else { throw UpdateProblem.needsRepair }
        defer { _ = close(child) }
        try check(child, identity: expected)
    }

    private func check(_ descriptor: Int32, identity: UpdateNode, ownerOnly: Bool = false) throws {
        var info = stat()
        guard unsafe fstat(descriptor, &info) == 0, info.st_dev == identity.device, info.st_ino == identity.inode,
              info.st_uid == identity.owner, !ownerOnly || info.st_mode & 0o077 == 0 else { throw UpdateProblem.needsRepair }
    }

    private func validateDirectories() throws {
        guard try UpdateNode(directory: parent) == parentIdentity, try UpdateNode(directory: control) == controlIdentity,
              try FileIdentity(file: runtimeLock) == readerIdentity else { throw UpdateProblem.protectedLocation }
        var info = stat()
        guard unsafe lstat(control.path, &info) == 0, info.st_mode & 0o022 == 0 else { throw UpdateProblem.protectedLocation }
    }

    /// Detect a filesystem that cannot exchange directories while both roles can still work.
    private func verifySwapSupport() throws {
        let first = control.appending(path: ".swap-probe-\(UUID().uuidString)")
        let second = control.appending(path: ".swap-probe-\(UUID().uuidString)")
        try UpdateFiles.makePrivateDirectory(first)
        defer { try? FileManager.default.removeItem(at: first) }
        try UpdateFiles.makePrivateDirectory(second)
        defer { try? FileManager.default.removeItem(at: second) }
        guard unsafe renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateProblem.protectedLocation
        }
    }

    private static func supportsLocalExchange(_ parent: URL) -> Bool {
        var status = statfs()
        guard unsafe statfs(parent.path, &status) == 0 else { return false }
        let flags = status.f_flags
        return flags & UInt32(MNT_LOCAL) != 0 && flags & UInt32(MNT_RDONLY) == 0
    }

    private static func setupLock(_ file: URL) throws -> FileIdentity {
        let descriptor = unsafe open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o644)
        if descriptor >= 0 {
            let result = fsync(descriptor)
            _ = close(descriptor)
            guard result == 0 else { throw UpdateProblem.needsRepair }
            try UpdateFiles.synchronize(file.deletingLastPathComponent())
        } else if errno != EEXIST {
            throw UpdateProblem.protectedLocation
        }
        return try FileIdentity(file: file)
    }

    private struct FileIdentity: Equatable, Sendable {
        let dev: Int32
        let inode: UInt64
        let owner: UInt32

        init(file: URL) throws {
            var info = stat()
            guard unsafe lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_mode & 0o022 == 0, info.st_nlink == 1 else { throw UpdateProblem.protectedLocation }
            dev = info.st_dev
            inode = info.st_ino
            owner = info.st_uid
        }
    }
}

struct UpdateInstallJournal: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case draining
        case prepared
        case exchanged
        case rollingBack
        case aborted
        case dataMayOpen
        case finished
        case repair
    }

    var format = 1
    let id: UUID
    let offer: UpdateOffer.Identity
    let old: UpdateBundle
    let new: UpdateBundle
    let oldNode: UpdateNode
    let newNode: UpdateNode
    let stageDirectory: UpdateNode
    var coordinatorPID: Int32?
    var phase = Phase.draining
}
