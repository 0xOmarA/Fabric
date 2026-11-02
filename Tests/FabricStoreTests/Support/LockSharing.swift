@testable import FabricStore
import Foundation

/// A child process that holds a second reference to the open file description of a lock file, as a process
/// spawned while the lock is held does until it execs or exits (backbone 3.2, F1).
///
/// The child is `/bin/sleep` with the lock file as its standard input: it never reads it, so the reference lasts
/// until `stop()`, which makes the shared-reference window of a concurrent spawn last as long as a test needs.
struct OpenFileSharer {
    /// The running child.
    private let process: Process

    /// Starts a child whose standard input is `handle`'s open file description.
    static func start(sharing handle: FileHandle) throws -> OpenFileSharer {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sleep")
        process.arguments = ["600"]
        process.standardInput = handle
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return OpenFileSharer(process: process)
    }

    /// Whether the child still runs, and so still references the file.
    var isRunning: Bool {
        process.isRunning
    }

    /// Ends the child and waits for it, dropping its reference.
    func stop() {
        process.terminate()
        process.waitUntilExit()
    }
}

/// What a lock attempt came to, without the open file, so tests can compare attempts.
enum LockAttemptOutcome: Equatable {
    /// The lock was taken.
    case locked
    /// Another open file description holds the lock.
    case held(HolderRecord)
    /// The file's folder is not there.
    case folderMissing
    /// The file could not be opened or locked.
    case failed(StoreFailure)

    /// The outcome of `attempt`; a taken lock is released when the attempt's file is dropped.
    init(_ attempt: LockAttempt) {
        switch attempt {
        case .locked: self = .locked
        case .held(let record): self = .held(record)
        case .folderMissing: self = .folderMissing
        case .failed(let failure): self = .failed(failure)
        }
    }
}

extension LockAttempt {
    /// The open, locked file when the attempt took the lock.
    var lockedHandle: FileHandle? {
        switch self {
        case .locked(let handle): handle
        case .held, .folderMissing, .failed: nil
        }
    }
}
