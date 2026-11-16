package import Foundation
internal import Synchronization

/// Scratch folders for tests, inside the repository and deleted when their scope ends.
///
/// Every test process owns one folder under the scratch root (`ScratchRoot`, by default
/// `<repository>/.build/test-scratch/`), claimed on first use and guarded by a lock the process holds until it
/// exits (`ProcessScratchFolder`). The first use also sweeps the folders of processes that are gone
/// (`ScratchSweep`). A normal exit deletes the process's folder; a crash or kill leaves it to the next sweep.
///
/// Tests get folders through scopes, never through the per-user temporary folder (lint L16):
///
/// ```swift
/// // a folder for one block, deleted when the block returns, throws or is cancelled
/// try await withScratchDirectory(named: "store") { folder in ... }
///
/// // a folder for the whole test: the `.scratchDirectory` trait (FabricTestScratchTesting) opens the scope,
/// // and helpers deep inside the test take folders from it
/// @Test(.scratchDirectory) func storeReopens() throws {
///     let folder = try TestScratch.newFolder(named: "store")
/// }
/// ```
package enum TestScratch {
    /// The innermost scope folder of the current task, inherited by child tasks and `Task {}`, not by
    /// `Task.detached`.
    @TaskLocal static var enclosing: ScratchNesting = .outside

    /// The innermost enclosing scope's folder (from `withScratchDirectory` or the `.scratchDirectory` trait).
    ///
    /// Servers, peers and stores that outlive one call take their folders from here (or from `newFolder`), so
    /// the scope of the test that started them still deletes them.
    package static func folder() throws(ScratchFailure) -> URL {
        switch enclosing {
        case .outside: throw .outsideScope
        case .inside(let folder): return folder
        }
    }

    /// Creates a new, uniquely named folder inside the innermost enclosing scope's folder; it is deleted with
    /// that scope.
    package static func newFolder(named label: String) throws(ScratchFailure) -> URL {
        try process().makeFolder(labelled: label, in: folder())
    }

    /// The name of a new user defaults domain for one test, inside the innermost enclosing scope: the absolute path of
    /// a file in a new folder there, which `UserDefaults(suiteName:)` takes as the domain's own property list. Nothing
    /// of it reaches `~/Library/Preferences`, and it is deleted with the scope, also when the test fails. A domain
    /// named like `fabric.tests.<UUID>` is written by `cfprefsd` to `~/Library/Preferences`, and removing it
    /// (`removePersistentDomain(forName:)`, `defaults delete`) leaves its empty file there for good: over 1,300 such
    /// files were found on 2026-11-15. Every test that needs a real `UserDefaults` of its own takes its name here.
    package static func newDefaultsDomain(named label: String) throws(ScratchFailure) -> String {
        try newFolder(named: label).appending(path: "defaults").path(percentEncoded: false)
    }

    /// This process's own folder under the root, claimed (and the root swept) on first use.
    ///
    /// Files of one test belong in scope folders. This folder is for what lives as long as the process: the
    /// harness's run folder when no runner names one (servers and peers shared by the process's tests), the
    /// facility's own checks and diagnostics. It is deleted at a normal exit and by the next sweep after a crash.
    package static func processFolder() throws(ScratchFailure) -> URL {
        try process().folder
    }

    /// The claimed folder of this process, or why it could not be claimed.
    static func process() throws(ScratchFailure) -> ProcessScratchFolder {
        try ProcessScratch.claimed.get()
    }
}

/// Whether a task runs inside a scratch scope.
enum ScratchNesting: Sendable {
    /// No scope encloses the task.
    case outside
    /// The innermost scope's folder.
    case inside(URL)
}

/// The process's folder, claimed once on first use.
package enum ProcessScratch {
    /// The claim made on first use; Swift runs a static initialiser exactly once, whichever thread gets there
    /// first.
    static let claimed: Result<ProcessScratchFolder, ScratchFailure> = claimForThisProcess()

    /// Where the first use takes its root from: the environment, a root named before it, or nothing more once taken.
    static let rootChoice = Mutex(RootChoice.environment)

    /// Makes `root` the root of this process's first use of the facility, in place of the root the environment names
    /// (`ScratchRoot.resolve(environment:)`): an exit-test child names a private root this way before it first touches
    /// the facility, so its real first use claims and sweeps in a root no other process uses. Throws
    /// `rootNamedAfterFirstUse` once the first use has taken its root, since the name would then change nothing.
    package static func useRoot(_ root: URL) throws(ScratchFailure) {
        try rootChoice.withLock { choice throws(ScratchFailure) in
            guard case .taken = choice else {
                choice = .named(root)
                return
            }
            throw .rootNamedAfterFirstUse(root)
        }
    }

    /// A process's first use of the facility in `root`: claims the process's own folder there, then sweeps `root`,
    /// so whatever processes that are gone left in it (`ScratchSweep`) goes before this process's tests run.
    ///
    /// The process's real first use runs this once on its resolved root (`claimed`); the facility's own tests run it
    /// on a private root no other process uses, so no sweep but this one can decide what is left there.
    package static func firstUse(of root: URL) throws(ScratchFailure) -> ProcessScratchFolder {
        let folder = try ProcessScratchFolder.claim(in: root)
        _ = ScratchSweep.run(in: root)
        return folder
    }
}

/// Where a process's first use of the facility takes its root from (`ProcessScratch.rootChoice`).
enum RootChoice: Sendable {
    /// The environment's root (`ScratchRoot.resolve(environment:)`); nothing was named.
    case environment
    /// A root named with `ProcessScratch.useRoot(_:)` before the first use.
    case named(URL)
    /// The first use has taken its root; naming another changes nothing.
    case taken
}

/// Claims this process's folder in its root and sweeps the root (`ProcessScratch.firstUse(of:)`), then registers the
/// folder's deletion at exit. The root is the one named with `ProcessScratch.useRoot(_:)`, else the environment's.
private func claimForThisProcess() -> Result<ProcessScratchFolder, ScratchFailure> {
    do throws(ScratchFailure) {
        let choice = ProcessScratch.rootChoice.withLock { choice in
            defer { choice = .taken }
            return choice
        }
        let root: URL
        if case .named(let named) = choice {
            root = named
        } else {
            root = try ScratchRoot.resolve(environment: ProcessInfo.processInfo.environment)
        }
        let folder = try ProcessScratch.firstUse(of: root)
        atexit(releaseProcessFolderAtExit)
        return .success(folder)
    } catch {
        return .failure(error)
    }
}

/// Deletes the process's folder when the process exits normally (`exit`, the end of `main`, the end of an
/// exit test); a process that dies of a signal leaves it to the next sweep.
private func releaseProcessFolderAtExit() {
    if case .success(let folder) = ProcessScratch.claimed {
        folder.release()
    }
}

/// Runs `body` with a new folder under this process's scratch folder and deletes the folder when `body`
/// returns or throws.
///
/// ```swift
/// try withScratchDirectory(named: "fixture") { folder in
///     try data.write(to: folder.appending(path: "input.json"))
/// }
/// ```
///
/// `TestScratch.folder()` and `TestScratch.newFolder(named:)` inside `body` refer to this folder.
package func withScratchDirectory<Value, Failure: Error>(
    named label: String, _ body: (URL) throws(Failure) -> Value
) throws(ScratchScopeFailure<Failure>) -> Value {
    let folder: URL
    do {
        folder = try openScope(labelled: label)
    } catch {
        throw .scratch(error)
    }
    defer { ScratchLog.remove(folder, what: "scratch scope folder") }
    let outcome = TestScratch.$enclosing.withValue(.inside(folder)) { () -> Result<Value, Failure> in
        do throws(Failure) {
            return .success(try body(folder))
        } catch {
            return .failure(error)
        }
    }
    switch outcome {
    case .success(let value): return value
    case .failure(let failure): throw .body(failure)
    }
}

/// Runs `body` with a new folder under this process's scratch folder and deletes the folder when `body`
/// returns, throws or ends because its task was cancelled.
///
/// ```swift
/// try await withScratchDirectory(named: "store") { folder in
///     let store = try await Store.open(at: folder)
///     ...
/// }
/// ```
///
/// `TestScratch.folder()` and `TestScratch.newFolder(named:)` inside `body`, and in the tasks it starts with
/// `async let`, task groups or `Task {}`, refer to this folder.
package func withScratchDirectory<Value, Failure: Error>(
    named label: String, _ body: (URL) async throws(Failure) -> Value
) async throws(ScratchScopeFailure<Failure>) -> Value {
    let folder: URL
    do {
        folder = try openScope(labelled: label)
    } catch {
        throw .scratch(error)
    }
    defer { ScratchLog.remove(folder, what: "scratch scope folder") }
    let outcome = await TestScratch.$enclosing.withValue(.inside(folder)) { () async -> Result<Value, Failure> in
        do throws(Failure) {
            return .success(try await body(folder))
        } catch {
            return .failure(error)
        }
    }
    switch outcome {
    case .success(let value): return value
    case .failure(let failure): throw .body(failure)
    }
}

/// Creates the folder of a new scope directly under the process's folder.
private func openScope(labelled label: String) throws(ScratchFailure) -> URL {
    let process = try TestScratch.process()
    return try process.makeFolder(labelled: label, in: process.folder)
}
