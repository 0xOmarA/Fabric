import FabricCore
@testable import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// File-system failures outside SQLite reach `StoreFailure` with the policy of backbone 5.2: `ENOSPC` is
/// `diskFull`, and any other error is `io` with a genuine SQLite extended code, never a raw `errno`.
@Suite(.scratchDirectory)
struct FileSystemFailureTests {
    /// Foundation reports a full disk as a Cocoa error wrapping the POSIX `ENOSPC`; the wrapped error is read,
    /// so creating the account folder, the spill folder or a lock file on a full disk pauses on free space
    /// (`storageFull`) instead of being retried as an I/O failure.
    @Test func outOfSpaceWrappedInAFoundationErrorIsDiskFull() {
        // Arrange
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let foundation = NSError(domain: NSCocoaErrorDomain, code: 512, userInfo: [NSUnderlyingErrorKey: posix])

        // Act
        let failures = [FileOperation.createDirectory, .createFile, .rename].map {
            StoreFailure(FileSystemFailure($0, error: foundation))
        }

        // Assert
        #expect(failures == [.diskFull, .diskFull, .diskFull])
        #expect(failures.map { $0.failureClass(under: .salvageReadOnly).name } == [.storageFull, .storageFull, .storageFull])
    }

    /// `CocoaError.fileWriteOutOfSpace` without an attached POSIX error still means `ENOSPC`.
    @Test func outOfSpaceCocoaErrorWithoutAPOSIXCauseIsDiskFull() {
        // Arrange
        let error = CocoaError(.fileWriteOutOfSpace)

        // Act
        let failure = FileSystemFailure(.createFile, error: error)

        // Assert
        #expect(failure.cause == .errno(ENOSPC))
        #expect(StoreFailure(failure) == .diskFull)
    }

    /// `EACCES` (13) and `ENOENT` (2) share their numbers with `SQLITE_FULL` and `SQLITE_INTERNAL`, so the
    /// `io` code is the SQLite VFS code of the operation that failed, and a failed `flock` from a direct system
    /// call maps the same way.
    @Test func otherErrorsCarryTheOperationsSQLiteCodeRatherThanTheirErrno() {
        // Arrange
        let denied = NSError(
            domain: NSCocoaErrorDomain, code: 513,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))])
        let missing = NSError(
            domain: NSCocoaErrorDomain, code: 4,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))])

        // Act
        let failures = [
            FileSystemFailure(.createDirectory, error: denied), FileSystemFailure(.excludeFromBackup, error: denied),
            FileSystemFailure(.openFile, error: missing), FileSystemFailure(.rename, error: missing),
            FileSystemFailure(.lock, errno: ENOLCK),
        ]

        // Assert
        #expect(failures.map(\.cause) == [.errno(EACCES), .errno(EACCES), .errno(ENOENT), .errno(ENOENT), .errno(ENOLCK)])
        #expect(failures.map(StoreFailure.init) == [.io(code: 778), .io(code: 778), .io(code: 14), .io(code: 778), .io(code: 3850)])
    }

    /// An error with no POSIX cause anywhere in its chain is reported as such and still classified as `io`.
    @Test func errorWithoutAPOSIXCauseIsAnIOFailureOfItsOperation() {
        // Arrange
        let error = CocoaError(.fileWriteUnknown)

        // Act
        let failure = FileSystemFailure(.createDirectory, error: error)

        // Assert
        #expect(failure.cause == .unreported)
        #expect(StoreFailure(failure) == .io(code: 778))
    }

    /// A database whose folder cannot be created (its parent is a regular file) fails with the folder
    /// operation's code, through the public opening path.
    @Test func databaseWhoseFolderCannotBeCreatedFailsWithTheDirectoryCode() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "store")
        let blocker = root.appending(path: "blocker")
        try Data("a file, not a folder".utf8).write(to: blocker)
        let url = blocker.appending(path: "nested").appending(path: "agent.sqlite")
        let modules = try SchemaModuleSet([NoteModule.self])

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            _ = try await SharedDatabase.open(url, kind: .agentStatus, modules: modules, profile: .agent)
        }

        // Assert
        #expect(failure == .io(code: 778))
        #expect(try Data(contentsOf: blocker) == Data("a file, not a folder".utf8))
    }
}
