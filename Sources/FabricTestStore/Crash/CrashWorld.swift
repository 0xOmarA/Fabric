package import FabricCore
package import FabricSQLite
package import Foundation
internal import Synchronization

/// One simulated process over a data root, killed in process instead of with `SIGKILL` (docs/TESTING.md "Crash
/// injection", DC 20.3, CR-W13-32).
///
/// A crash test used to start a child process, kill it at a crash point and open the root again in a new one: a
/// process launch per point, and real-time waits for the child to get there. A world runs the composition in the
/// test process instead, one *incarnation* at a time, each inside a `CrashScope` of its own bound to the root. When a
/// `halt` rule of the scope matches, at that instant and on the reaching thread:
///
/// 1. the incarnation dies: every later crash point of its tasks fails, and every double that checks
///    `CrashWorld.current` drops its calls (`MemoryKeychain`), so nothing it does afterwards reaches the outside;
/// 2. the root is cloned beside itself, copy-on-write, under the TestVFS world lock, so the clone holds exactly the
///    files between two I/O calls, without `-shm` files (SQLite rebuilds the WAL index, as the next opener after a
///    real kill does) and without `.lock` files (the kernel released every `flock`); every later SQLite call of the
///    incarnation is dropped;
/// 3. its body and the tasks it spawned are cancelled.
///
/// When the run returns, those tasks have been awaited and the incarnation's end actions (closing its stores) have
/// run, the old root is deleted and the clone is renamed into place: the next incarnation (the successor) opens the
/// same absolute paths and sees what a process opening them after a real kill would see. A world that is never killed
/// keeps its root.
///
/// What the clone cannot hold is spelled out in DC 20.3: files written outside SQLite are cloned at the instant but
/// not under the lock, and kernel behaviour (a `flock` released by death, a dead process's `-shm`) is modelled, not
/// exercised; the one real kill per store kind covers it.
///
/// ```swift
/// let world = try CrashWorld(root: fixture.root.root)
/// let killed = try await world.run(rules: [CrashScopeRule(name: "store.beforeCommit", match: .occurrence(2), action: .halt)]) { process in
///     let writer = try await fixture.writer(checkpoints: .manual)
///     process.onEnd { await writer.release() }
///     try await writer.insertProbe(label: "first")
///     try await writer.insertProbe(label: "second")
/// }
/// let successor = try await world.run { process in try await fixture.labels() }
/// ```
package final class CrashWorld: Sendable {
    /// The root folder every incarnation runs on; the world's `CrashScope`s own it.
    package let root: URL
    /// Where a kill builds its clone, beside the root, before the swap renames it into place.
    private let successorRoot: URL
    /// Whether an incarnation runs, and the storage world that files opened between incarnations join.
    private let state: Mutex<CrashWorldState>

    /// A world over the existing folder `root`. Its SQLite files join a TestVFS world from now on.
    package init(root: URL) throws(CrashWorldFailure) {
        let standardized = root.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path(percentEncoded: false)) else {
            throw .missingRoot(path: standardized.path(percentEncoded: false))
        }
        self.root = standardized
        successorRoot = standardized.deletingLastPathComponent()
            .appending(path: standardized.lastPathComponent + ".successor", directoryHint: .isDirectory)
        state = Mutex(CrashWorldState(phase: .idle, storage: try Self.storage(at: standardized)))
    }

    /// The incarnation the calling code belongs to: the one whose crash scope the calling task carries (also across a
    /// thread hop that `CrashPoints.bound` carries it over, such as a Keychain item lane). `nil` outside every scope.
    ///
    /// A double that models state the operating system keeps across a kill (a server, the Keychain, the notification
    /// center) checks it and drops every call whose incarnation is no longer alive, as a dead process's calls never
    /// arrive. A plain `CrashPoints.withRules` scope counts as an incarnation too: its `halt` kills it the same way.
    package static var current: CrashIncarnation? {
        CrashPoints.scope.map(CrashIncarnation.init(scope:))
    }

    /// Runs one incarnation: `body` in a task of its own inside a new crash scope over the root arming `rules`, then
    /// the end of the incarnation (its spawned tasks cancelled and awaited, its end actions run), then, when a `halt`
    /// rule killed it, the swap of the clone into place. Runs never overlap.
    package func run<Value: Sendable, Failure: Error>(
        rules: [CrashScopeRule] = [], _ body: @escaping @Sendable (CrashProcess) async throws(Failure) -> Value
    ) async throws(CrashWorldFailure) -> CrashRun<Value, Failure> {
        try begin()
        defer { state.withLock { $0.phase = .idle } }
        try Self.removeIfPresent(successorRoot)
        let storage = try Self.storage(at: root)
        state.withLock { $0.storage = storage }
        let life = IncarnationLife(storage: storage, successorRoot: successorRoot)
        let scope = CrashScope(world: root, rules: rules) { boundary in life.halt(at: boundary) }
        let process = CrashProcess(incarnation: CrashIncarnation(scope: scope), storage: storage, life: life)
        let task = Activity.untracked.root("crashWorld.incarnation") { () async -> Result<Value, Failure> in
            await CrashPoints.withScope(scope) { () async -> Result<Value, Failure> in
                do throws(Failure) {
                    return .success(try await body(process))
                } catch {
                    return .failure(error)
                }
            }
        }
        life.adoptBody(CrashWorldTask(task))
        let outcome = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        await life.end(in: scope)
        let end = try finish(life)
        return CrashRun(outcome: outcome, end: end, boundaries: scope.boundaries, faults: scope.faults)
    }

    /// Marks a run as started, refusing a second one while the first runs.
    private func begin() throws(CrashWorldFailure) {
        let started = state.withLock { state -> Bool in
            guard case .idle = state.phase else {
                return false
            }
            state.phase = .running
            return true
        }
        guard started else {
            throw .alreadyRunning
        }
    }

    /// How the incarnation ended; a killed one's clone replaces the root and a fresh storage world takes the files
    /// opened from now on.
    private func finish(_ life: IncarnationLife) throws(CrashWorldFailure) -> CrashRunEnd {
        switch life.death {
        case .alive:
            return .survived
        case .dead(let boundary, let clone):
            try clone.get()
            try swapSuccessorIntoPlace()
            let storage = try Self.storage(at: root)
            state.withLock { $0.storage = storage }
            return .killed(boundary)
        }
    }

    /// Deletes the dead incarnation's root and renames the clone into its place.
    private func swapSuccessorIntoPlace() throws(CrashWorldFailure) {
        let manager = FileManager.default
        do {
            try manager.removeItem(at: root)
        } catch {
            throw .fileSystem(path: root.path(percentEncoded: false), reason: String(describing: error))
        }
        do {
            try manager.moveItem(at: successorRoot, to: root)
        } catch {
            throw .fileSystem(path: successorRoot.path(percentEncoded: false), reason: String(describing: error))
        }
    }

    /// A new TestVFS world over `root`: the SQLite files opened under it from now on are counted and can be killed.
    private static func storage(at root: URL) throws(CrashWorldFailure) -> SQLiteTestWorld {
        do {
            return try TestStorage.world(at: root)
        } catch {
            throw .storage(error)
        }
    }

    /// Deletes a clone a failed earlier run left behind.
    private static func removeIfPresent(_ folder: URL) throws(CrashWorldFailure) {
        let path = folder.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else {
            return
        }
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            throw .fileSystem(path: path, reason: String(describing: error))
        }
    }
}

/// One incarnation of a crash world as the code inside it sees it: its scope's root and whether it is still alive.
package struct CrashIncarnation: Sendable {
    /// The incarnation's crash scope; its life is the incarnation's.
    private let scope: CrashScope

    /// The incarnation of `scope`.
    init(scope: CrashScope) {
        self.scope = scope
    }

    /// The world's root.
    package var root: URL {
        scope.world
    }

    /// Alive, or halted at a boundary.
    package var life: CrashWorldLife {
        scope.life
    }

    /// Whether no `halt` has killed the incarnation: a double serves only calls of a live one.
    package var isAlive: Bool {
        scope.life == .alive
    }

    /// Arms `rule` in the incarnation's scope from now on, last.
    func arm(_ rule: CrashScopeRule) {
        scope.arm(rule)
    }
}

/// What the body of an incarnation gets: its incarnation, its storage world, and the tasks and end actions that make
/// up the simulated process.
package final class CrashProcess: Sendable {
    /// The incarnation.
    package let incarnation: CrashIncarnation
    /// The TestVFS world of the files the incarnation opens: its sync ledger and I/O ordinals. Arm I/O faults other
    /// than `kill` here; a world dies only through a `halt` rule.
    package let storage: SQLiteTestWorld
    /// The incarnation's tasks, end actions and death.
    private let life: IncarnationLife

    /// The process of one incarnation.
    init(incarnation: CrashIncarnation, storage: SQLiteTestWorld, life: IncarnationLife) {
        self.incarnation = incarnation
        self.storage = storage
        self.life = life
    }

    /// Starts `operation` as a task of the incarnation, counted by `activity`: it inherits the scope, is cancelled at
    /// the kill or when the body returns, and is awaited before the run returns. A dead incarnation starts nothing.
    package func spawn(
        _ label: String, in activity: Activity = .untracked, _ operation: @escaping @Sendable () async -> Void
    ) {
        life.spawn(label, in: activity, operation)
    }

    /// Adds `action` to what runs when the incarnation ends, after its tasks were awaited and before the swap, last
    /// added first; it runs inside the incarnation's scope, so after a kill its crash points fail. Close the stores
    /// here so the files are free and their descriptors closed, as a dying process's are.
    package func onEnd(_ action: @escaping @Sendable () async -> Void) {
        life.onEnd(action)
    }

    /// Arms `rule` in the incarnation's scope from now on: a rule whose action needs the incarnation's storage (a
    /// crash matrix's imaging `observe`), which `CrashWorld.run(rules:_:)` cannot be handed before the run starts.
    package func arm(_ rule: CrashScopeRule) {
        incarnation.arm(rule)
    }
}

/// The root of an incarnation copied as a kill at this instant would leave it, while the incarnation lives on
/// (CR-W13-65): what a crash matrix takes at every boundary of one run instead of killing a run per boundary.
enum RootImage {
    /// The image of `root` (the root of `storage`) at this instant, under the TestVFS world lock, without killing the
    /// world: `previous` when the root holds exactly its files (nothing was written since it was taken), otherwise a
    /// copy in `destination` (which must not exist) as `halt` clones it, without `-shm` and `.lock` files. Call it on
    /// the thread that reached the boundary, from an `observe` action, so the image holds exactly the files between
    /// two I/O calls.
    static func take(of storage: SQLiteTestWorld, root: URL, into destination: URL, unlessEqualTo previous: URL?) throws(CrashWorldFailure) -> URL {
        let taken: URL
        do throws(PowerLossFailure) {
            taken = try storage.snapshot { instant throws(PowerLossFailure) -> URL in
                if let previous, try ImageFiles.same(root, previous) {
                    return previous
                }
                try instant.clone(into: destination)
                return destination
            }
        } catch {
            throw .clone(error)
        }
        if taken == destination {
            try RootClone.removeLockFiles(under: destination)
        }
        return taken
    }
}

/// Compares a root with an image of it, file by file.
private enum ImageFiles {
    /// Whether `root` holds the files of the image `image` (relative paths, kinds and bytes), leaving out the root's
    /// `-shm` and `.lock` files, which no image holds.
    static func same(_ root: URL, _ image: URL) throws(PowerLossFailure) -> Bool {
        do {
            let rootEntries = try entries(under: root)
            guard rootEntries == (try entries(under: image)) else {
                return false
            }
            for (path, entry) in rootEntries where entry != .folder {
                let left = try Data(contentsOf: root.appending(path: path), options: .alwaysMapped)
                let right = try Data(contentsOf: image.appending(path: path), options: .alwaysMapped)
                guard left == right else {
                    return false
                }
            }
            return true
        } catch {
            throw .fileSystem(path: image.path(percentEncoded: false), reason: String(describing: error))
        }
    }

    /// Every entry under `folder` by relative path, without `-shm` and `.lock` files.
    private static func entries(under folder: URL) throws -> [String: ImageEntry] {
        let base = folder.standardizedFileURL.path(percentEncoded: false)
        var found: [String: ImageEntry] = [:]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else {
            return found
        }
        for case let entry as URL in walker where entry.pathExtension != "lock" && !entry.lastPathComponent.hasSuffix("-shm") {
            let path = String(entry.standardizedFileURL.path(percentEncoded: false).dropFirst(base.count))
            let values = try entry.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            found[path] = values.isRegularFile == true ? .file(bytes: values.fileSize ?? 0) : .folder
        }
        return found
    }
}

/// One entry of a root or an image, as the two are compared.
private enum ImageEntry: Hashable {
    /// A folder.
    case folder
    /// A regular file of this size.
    case file(bytes: Int)
}

/// How one incarnation of a crash world went.
package struct CrashRun<Value: Sendable, Failure: Error>: Sendable {
    /// What the body returned or threw. After a kill this is what the doomed body did with its failed calls.
    package let outcome: Result<Value, Failure>
    /// Whether the incarnation survived or where it was killed.
    package let end: CrashRunEnd
    /// Every point the incarnation reached while alive, in order, with world ordinals.
    package let boundaries: [CrashBoundary]
    /// The out-of-scope reaches of store boundaries under the root while the incarnation ran.
    package let faults: [CrashScopeFault]
}

/// How an incarnation ended.
package enum CrashRunEnd: Sendable, Hashable {
    /// No `halt` rule matched; the root stays as the incarnation left it.
    case survived
    /// A `halt` rule matched at this boundary; the root now holds the clone taken there.
    case killed(CrashBoundary)
}

/// Why a crash world could not run.
package enum CrashWorldFailure: Error, Sendable, Equatable {
    /// The root folder does not exist.
    case missingRoot(path: String)
    /// A run was started while another one ran.
    case alreadyRunning
    /// The TestVFS world over the root could not be registered.
    case storage(SQLiteFailure)
    /// Cloning the root at the kill failed.
    case clone(PowerLossFailure)
    /// Deleting, moving or cleaning a folder of the world failed.
    case fileSystem(path: String, reason: String)
}

/// Whether a world runs an incarnation, and the storage world of files opened outside one.
private struct CrashWorldState: ~Copyable {
    /// Running or idle.
    var phase: CrashWorldPhase
    /// The newest storage world over the root, kept alive because the test VFS holds worlds weakly.
    var storage: SQLiteTestWorld
}

/// Whether a world runs an incarnation.
private enum CrashWorldPhase {
    /// No run.
    case idle
    /// A run is under way.
    case running
}

/// The tasks, end actions and death of one incarnation.
final class IncarnationLife: Sendable {
    /// The storage world the kill clones under the lock of.
    private let storage: SQLiteTestWorld
    /// Where the clone goes.
    private let successorRoot: URL
    /// Death, tasks and end actions.
    private let state = Mutex(IncarnationState())

    /// The life of an incarnation over `storage`, cloning into `successorRoot` when it dies.
    init(storage: SQLiteTestWorld, successorRoot: URL) {
        self.storage = storage
        self.successorRoot = successorRoot
    }

    /// Whether the incarnation died, where, and how its clone went.
    var death: IncarnationDeath {
        state.withLock { $0.death }
    }

    /// The kill, run once on the thread that reached the halting boundary: clones the root under the storage
    /// world's lock (which drops every later SQLite call of the incarnation), then cancels the body and the tasks.
    func halt(at boundary: CrashBoundary) {
        let clone = Result { () throws(CrashWorldFailure) in
            do throws(PowerLossFailure) {
                try storage.kill { instant throws(PowerLossFailure) in try instant.clone(into: successorRoot) }
            } catch {
                throw .clone(error)
            }
            try RootClone.removeLockFiles(under: successorRoot)
        }
        let doomed = state.withLock { state -> [CrashWorldTask] in
            guard case .alive = state.death else {
                return []
            }
            state.death = .dead(boundary, clone)
            return state.tasks + (state.body.map { [$0] } ?? [])
        }
        doomed.forEach { $0.cancel() }
    }

    /// Records the body's task, cancelling it at once when the incarnation already died.
    func adoptBody(_ task: CrashWorldTask) {
        let dead = state.withLock { state -> Bool in
            state.body = task
            if case .dead = state.death {
                return true
            }
            return false
        }
        if dead {
            task.cancel()
        }
    }

    /// Starts and records a task, unless the incarnation died or ended.
    func spawn(_ label: String, in activity: Activity, _ operation: @escaping @Sendable () async -> Void) {
        state.withLock { state in
            guard state.admitsTasks else {
                return
            }
            state.tasks.append(CrashWorldTask(activity.root(label) { await operation() }))
        }
    }

    /// Records an end action.
    func onEnd(_ action: @escaping @Sendable () async -> Void) {
        state.withLock { state in
            if case .running = state.stage {
                state.endActions.append(action)
            }
        }
    }

    /// Ends the incarnation: no new task starts, every task is cancelled and awaited, then the end actions run in
    /// `scope`, last added first.
    ///
    /// The life lets go of its body, its tasks and its end actions as it takes them (CR-W13-112). A task the incarnation
    /// left parked for good (a stream nobody finishes, a request a server never answers) still carries the scope, whose
    /// halt handler holds this life; were the life to keep its end actions, everything they captured (a simulated
    /// process's runtime, registry and stores) would stay reachable through that task long after the run returned.
    func end(in scope: CrashScope) async {
        let (tasks, actions) = state.withLock { state -> ([CrashWorldTask], [@Sendable () async -> Void]) in
            state.stage = .ended
            defer {
                state.body = nil
                state.tasks = []
                state.endActions = []
            }
            return (state.tasks, state.endActions)
        }
        tasks.forEach { $0.cancel() }
        for task in tasks {
            await task.finish()
        }
        for action in actions.reversed() {
            await CrashPoints.withScope(scope) { await action() }
        }
    }
}

/// Whether an incarnation died.
enum IncarnationDeath: Sendable {
    /// No `halt` matched.
    case alive
    /// A `halt` matched at the boundary; the clone of the root succeeded or failed.
    case dead(CrashBoundary, Result<Void, CrashWorldFailure>)
}

/// The mutable part of an incarnation's life.
private struct IncarnationState: Sendable {
    /// Alive or dead.
    var death = IncarnationDeath.alive
    /// Running, or ended (its tasks were collected).
    var stage = IncarnationStage.running
    /// The body's task, once recorded.
    var body: CrashWorldTask?
    /// The spawned tasks.
    var tasks: [CrashWorldTask] = []
    /// What runs at the end.
    var endActions: [@Sendable () async -> Void] = []

    /// Whether a new task may start: the incarnation is alive and has not ended.
    var admitsTasks: Bool {
        guard case .alive = death, case .running = stage else {
            return false
        }
        return true
    }
}

/// Whether an incarnation still takes tasks and end actions.
private enum IncarnationStage: Sendable {
    /// Its body runs.
    case running
    /// Its tasks were collected for the end.
    case ended
}

/// A task of an incarnation, as the world cancels and awaits it.
struct CrashWorldTask: Sendable {
    /// Cancels the task.
    let cancel: @Sendable () -> Void
    /// Returns when the task has ended.
    let finish: @Sendable () async -> Void

    /// The handle of `task`.
    init<Success: Sendable>(_ task: Task<Success, Never>) {
        cancel = { task.cancel() }
        finish = { _ = await task.value }
    }
}

/// The part of a kill's clone the test VFS does not do.
private enum RootClone {
    /// Deletes every `.lock` file under `folder`: the kernel released the dead process's `flock`s, and the successor
    /// creates the files again when it locks.
    static func removeLockFiles(under folder: URL) throws(CrashWorldFailure) {
        let manager = FileManager.default
        guard let walker = manager.enumerator(at: folder, includingPropertiesForKeys: nil) else {
            return
        }
        for case let file as URL in walker where file.pathExtension == "lock" {
            do {
                try manager.removeItem(at: file)
            } catch {
                throw .fileSystem(path: file.path(percentEncoded: false), reason: String(describing: error))
            }
        }
    }
}
