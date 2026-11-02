import Darwin
import Foundation
import Synchronization
import System

/// A second OS process for the two-process tests of this target: this same test bundle, started again through the
/// Swift Testing helper with a filter that selects only `PlatformChildProcess`, with environment values naming its
/// scenario, the folder it reports into and the namespace or subsystem it uses. Parent and child coordinate through
/// marker files in the folder, and every wait is on an event: a vnode source on the folder reports each marker the
/// child writes, and the process's termination handler reports its exit, so nothing polls or reads a clock (lint L17,
/// L19). A child that never writes a marker and never exits is the runner's watchdog's to report.
struct PlatformChild {
    /// The environment value naming the scenario.
    static let scenarioVariable = "FABRIC_PLATFORM_CHILD_SCENARIO"
    /// The environment value naming the folder.
    static let folderVariable = "FABRIC_PLATFORM_CHILD_FOLDER"
    /// The environment value naming the signal namespace or the log subsystem.
    static let namespaceVariable = "FABRIC_PLATFORM_CHILD_NAMESPACE"

    /// The running child.
    let process: Process
    /// The folder it reports into.
    let folder: URL
    /// The folder's changes and the child's exit, as they happen.
    let watch: ChildWatch

    /// Starts the child for `scenario` reporting into `folder`, using `namespace`; the folder is watched and the exit
    /// observed before the child starts, so no marker and no exit goes unseen.
    static func start(_ scenario: PlatformChildScenario, folder: URL, namespace: String) throws -> PlatformChild {
        let arguments = ProcessInfo.processInfo.arguments
        guard let bundleFlag = arguments.firstIndex(of: "--test-bundle-path"), bundleFlag + 1 < arguments.count, let helper = arguments.first else {
            throw PlatformChildError.unsupportedRunner(arguments)
        }
        let bundle = arguments[bundleFlag + 1]
        let watch = try ChildWatch(folder: folder)
        let process = Process()
        process.executableURL = URL(filePath: helper)
        process.arguments = ["--test-bundle-path", bundle, "--filter", "PlatformChildProcess", bundle, "--testing-library", "swift-testing"]
        var environment = ProcessInfo.processInfo.environment
        environment[scenarioVariable] = scenario.rawValue
        environment[folderVariable] = folder.path(percentEncoded: false)
        environment[namespaceVariable] = namespace
        environment["TMPDIR"] = folder.path(percentEncoded: false)
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in watch.childExited() }
        try process.run()
        return PlatformChild(process: process, folder: folder, watch: watch)
    }

    /// Waits for the marker `name` and returns its text; fails when the child exits without writing it.
    func marker(_ name: String) async throws -> String {
        let url = folder.appending(path: name)
        var changes = watch.changes.makeAsyncIterator()
        while !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            guard !watch.hasExited, await changes.next() != nil else {
                throw PlatformChildError.markerMissing(name)
            }
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Waits for the child to exit, then stops watching its folder.
    func finish() async {
        var changes = watch.changes.makeAsyncIterator()
        while !watch.hasExited, await changes.next() != nil {}
        process.waitUntilExit()
        watch.stop()
    }
}

/// The events a parent waits on: each change of the child's folder (a marker written) and the child's exit, merged
/// into one stream that keeps the newest wakeup, so a wait that starts after the event still sees it.
final class ChildWatch: Sendable {
    /// One wakeup per folder change or exit; the waiter checks what it waits for after each.
    let changes: AsyncStream<Void>
    /// Feeds `changes`.
    private let continuation: AsyncStream<Void>.Continuation
    /// The vnode source on the folder's descriptor.
    private let source: any DispatchSourceFileSystemObject
    /// Whether the child exited.
    private let exited = Mutex(false)

    /// Watches `folder` for writes from now on.
    init(folder: URL) throws {
        let descriptor: FileDescriptor
        do {
            descriptor = try FileDescriptor.open(FilePath(folder.path(percentEncoded: false)), .readOnly, options: .eventOnly)
        } catch {
            throw PlatformChildError.folderNotWatchable(folder.path(percentEncoded: false), String(describing: error))
        }
        (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor.rawValue, eventMask: [.write, .extend, .rename, .link], queue: DispatchQueue(label: "app.fabric.test.platformChild"))
        let continuation = continuation
        source.setEventHandler { continuation.yield() }
        source.setCancelHandler { try? descriptor.close() }
        source.resume()
    }

    /// Whether the child has exited.
    var hasExited: Bool {
        exited.withLock { $0 }
    }

    /// Records the exit and wakes the waiter.
    func childExited() {
        exited.withLock { $0 = true }
        continuation.yield()
    }

    /// Stops the vnode source and ends the stream.
    func stop() {
        source.cancel()
        continuation.finish()
    }

    /// A watch released without `stop()` (a test that threw) still closes its descriptor.
    deinit {
        source.cancel()
    }
}

/// What a child process does.
enum PlatformChildScenario: String {
    /// Receives signals over `DistributedProcessSignals`, writes them down after the terminator and answers with
    /// `agentStatusChanged`.
    case signalEcho
    /// Logs markers under the test's subsystem and exports its own process store.
    case logExport

    /// The scenario this process was started for, if it is a child.
    static var current: PlatformChildScenario? {
        ProcessInfo.processInfo.environment[PlatformChild.scenarioVariable].flatMap(PlatformChildScenario.init(rawValue:))
    }
}

/// The child's environment values.
struct PlatformChildEnvironment {
    /// The folder it reports into.
    let folder: URL
    /// The namespace or subsystem.
    let namespace: String

    /// The values of this process.
    static func current() throws -> PlatformChildEnvironment {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment[PlatformChild.folderVariable], let namespace = environment[PlatformChild.namespaceVariable] else {
            throw PlatformChildError.notAChild
        }
        return PlatformChildEnvironment(folder: URL(filePath: folder), namespace: namespace)
    }

    /// Writes `text` to the marker `name` atomically, so the parent never reads half of it.
    func write(_ text: String, to name: String) throws {
        try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
    }
}

/// Why a child process could not be used.
enum PlatformChildError: Error {
    /// The test runner's arguments do not name a test bundle.
    case unsupportedRunner([String])
    /// The child exited without creating the marker.
    case markerMissing(String)
    /// The folder could not be opened for a vnode watch (its path and the error).
    case folderNotWatchable(String, String)
    /// The child's environment values are missing.
    case notAChild
}
