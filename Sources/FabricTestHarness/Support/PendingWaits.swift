internal import FabricCore
internal import FabricJSON
package import FabricTestScratch
package import Foundation
internal import Synchronization
internal import os

/// What each test of this process is waiting on, so a hang names its wait (docs/TESTING.md section 2, Waiting).
///
/// No harness wait has a deadline. A counterpart that never answers, a server that never logs its listening line or
/// a process that never exits parks its test for good, and the only guard is the runner's no-progress watchdog
/// (`scripts/test.sh`): when no test ends for five minutes it stops the run and reports every unfinished test with
/// the waits this registry holds for it, as hang work items. The run fails and nothing retries.
///
/// `scripts/test.sh` names a journal file in `FABRIC_PENDING_WAITS` for each `swift test` call. Every registration
/// and every end is appended there as one JSON line as it happens, so the journal is current even when the process
/// is wedged too hard to answer a signal, and the watchdog reads it after the kill:
///
/// ```
/// {"wait":3,"process":4711,"test":"FabricIntegrationTests.NioPeerTests/send()/NioPeerTests.swift:20:6","awaits":"1:@alice:fabric.test to answer sync_once (command 3)"}
/// {"done":3,"process":4711}
/// ```
package enum PendingWaits {
    /// The variable through which the runner names this process's journal.
    package static let journalVariable = "FABRIC_PENDING_WAITS"

    /// The process's registry: journalled to the file the runner names, in memory alone without one.
    package static let shared = PendingWaitRegistry(
        journal: .named(in: ProcessInfo.processInfo.environment),
        process: ProcessInfo.processInfo.processIdentifier)
}

/// One wait a test is parked on.
package struct PendingWait: Sendable, Equatable {
    /// Its registration number in this registry, in the order the waits began.
    package let number: Int
    /// The test whose task began the wait.
    package let test: RunningTest
    /// What it waits for, in words, naming the counterpart: "1:@alice:fabric.test to answer sync_once (command 3)".
    package let awaits: String
}

/// Where a registry records its waits besides its own memory.
package enum PendingWaitJournal: Sendable, Equatable {
    /// Nowhere: a `swift test` run outside the runner, or a registry a test makes for itself.
    case memoryOnly
    /// Appended to this file, one JSON line per registration and per end.
    case file(URL)

    /// The journal `environment` names in `PendingWaits.journalVariable`; memory alone when it names none.
    package static func named(in environment: [String: String]) -> PendingWaitJournal {
        guard let path = environment[PendingWaits.journalVariable], !path.isEmpty else {
            return .memoryOnly
        }
        return .file(URL(filePath: path, directoryHint: .notDirectory))
    }
}

/// The waits of one process (`PendingWaits.shared`), or of one test that makes a registry of its own.
///
/// `awaiting(_:_:)` holds a wait for exactly as long as its body runs. The registry is a diagnostic: it never
/// changes what the body does, and a journal it cannot write only leaves the hang report without the waits (the
/// failure is logged once).
package final class PendingWaitRegistry: Sendable {
    /// The pending waits, the journal and the callers of `sighting(where:)`.
    private let state: Mutex<RegistryState>
    /// The process ID every journal line carries, since one runner call starts one test process per bundle.
    private let process: Int32

    /// A registry that journals to `journal`, stamping each line with `process`.
    package init(journal: PendingWaitJournal, process: Int32) {
        self.state = Mutex(RegistryState(journal: JournalState.opening(journal)))
        self.process = process
    }

    /// Runs `body` with a wait for `what` registered against the current test (`RunningTest.current`), and ends
    /// the wait when `body` returns or throws, also when its task is cancelled.
    package func awaiting<Value, Failure: Error>(
        _ what: String, _ body: () async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        let number = begin(PendingWaitRequest(test: RunningTest.current, awaits: what))
        defer { end(number) }
        return try await body()
    }

    /// The waits pending now, in the order they began.
    package var pending: [PendingWait] {
        state.withLock { registry in registry.pending.values.sorted { $0.number < $1.number } }
    }

    /// Waits until a pending wait satisfies `predicate` and returns it: the earliest one pending now, or else the
    /// first to register afterwards. A test uses it to know a wait it started on another task has begun.
    package func sighting(where predicate: @escaping @Sendable (PendingWait) -> Bool) async -> PendingWait {
        await ExternalWait.wait(on: "harness.pending-waits") { (resumer: TrackedResumer<PendingWait, Never>) in
            let present = state.withLock { registry -> PendingWait? in
                if let match = registry.pending.values.sorted(by: { $0.number < $1.number }).first(where: predicate) {
                    return match
                }
                registry.watchers.append(SightingWatcher(predicate: predicate, resumer: resumer))
                return nil
            }
            if let present {
                resumer.resume(returning: present)
            }
        }
    }

    /// Registers a wait, journals it and wakes the watchers it satisfies; returns its number.
    private func begin(_ request: PendingWaitRequest) -> Int {
        let woken = state.withLock { registry -> WokenWatchers in
            let wait = PendingWait(number: registry.nextNumber, test: request.test, awaits: request.awaits)
            registry.nextNumber += 1
            registry.pending[wait.number] = wait
            registry.journal = registry.journal.appending(Self.beginLine(of: wait, process: process))
            let matching = registry.watchers.filter { $0.predicate(wait) }
            registry.watchers.removeAll { $0.predicate(wait) }
            return WokenWatchers(wait: wait, watchers: matching)
        }
        for watcher in woken.watchers {
            watcher.resumer.resume(returning: woken.wait)
        }
        return woken.wait.number
    }

    /// Ends wait `number` and journals its end.
    private func end(_ number: Int) {
        state.withLock { registry in
            registry.pending[number] = nil
            let line: JSONValue = ["done": .number(JSONNumber(number)), "process": .number(JSONNumber(Int(process)))]
            registry.journal = registry.journal.appending(line)
        }
    }

    /// The journal line of a wait that began.
    private static func beginLine(of wait: PendingWait, process: Int32) -> JSONValue {
        let test: JSONValue =
            switch wait.test {
            case .outsideAnyTest: .null
            case .test(let id): .string(id)
            }
        return [
            "wait": .number(JSONNumber(wait.number)), "process": .number(JSONNumber(Int(process))), "test": test,
            "awaits": .string(wait.awaits),
        ]
    }
}

/// A wait about to begin: whose it is and what it waits for.
private struct PendingWaitRequest {
    /// The test whose task begins it.
    let test: RunningTest
    /// What it waits for.
    let awaits: String
}

/// The guarded state of a registry.
private struct RegistryState {
    /// Where the journal stands.
    var journal: JournalState
    /// The number the next wait gets.
    var nextNumber = 1
    /// The pending waits by number.
    var pending: [Int: PendingWait] = [:]
    /// The callers of `sighting(where:)` no pending wait satisfied yet.
    var watchers: [SightingWatcher] = []
}

/// One caller of `sighting(where:)` still waiting.
private struct SightingWatcher {
    /// Which wait it waits for.
    let predicate: @Sendable (PendingWait) -> Bool
    /// Resumes the caller.
    let resumer: TrackedResumer<PendingWait, Never>
}

/// A new wait and the watchers it satisfied, resumed outside the lock.
private struct WokenWatchers {
    /// The wait that began.
    let wait: PendingWait
    /// The watchers it satisfied.
    let watchers: [SightingWatcher]
}

/// Whether a registry's journal is written.
///
/// Every test process of one runner call (one per test bundle, and an exit-test child) appends to the same journal,
/// so its descriptor is set to `O_APPEND`: the kernel places each write at the end of the file as the write happens.
/// A seek to the end followed by a write would let two processes seek to the same end and overwrite each other's
/// line, losing a begin or an end the hang report needs. Each line goes out in one write.
private enum JournalState {
    /// No journal.
    case memoryOnly
    /// Lines go to this file, open for appending.
    case writing(FileHandle)
    /// The journal could not be opened or written; the failure was logged and nothing more is written.
    case failed

    /// The log of journal failures.
    private static let logger = Logger(subsystem: "app.fabric.mac.tests", category: "pending-waits")

    /// The state of a registry that journals to `journal`: the file opened (made when missing) and switched to
    /// appending before its first write, or `failed`. `O_APPEND` is set with `fcntl`, which takes integers only, so
    /// the harness needs neither System's `FileDescriptor` nor `unsafe` code for it.
    static func opening(_ journal: PendingWaitJournal) -> JournalState {
        switch journal {
        case .memoryOnly:
            return .memoryOnly
        case .file(let url):
            let path = url.path(percentEncoded: false)
            if !FileManager.default.fileExists(atPath: path) {
                _ = FileManager.default.createFile(atPath: path, contents: nil)
            }
            let handle: FileHandle
            do {
                handle = try FileHandle(forWritingTo: url)
            } catch {
                logger.error("cannot open the pending-wait journal \(path, privacy: .public): \(error, privacy: .public)")
                return .failed
            }
            let flags = fcntl(handle.fileDescriptor, F_GETFL)
            guard flags >= 0, fcntl(handle.fileDescriptor, F_SETFL, flags | O_APPEND) == 0 else {
                let failure = errno
                logger.error("cannot append to the pending-wait journal \(path, privacy: .public): errno \(failure)")
                try? handle.close()
                return .failed
            }
            return .writing(handle)
        }
    }

    /// This state after appending `line`, in one write the kernel places at the end of the file whatever the other
    /// test processes of the run wrote since: unchanged, or `failed` when the write fails.
    func appending(_ line: JSONValue) -> JournalState {
        guard case .writing(let handle) = self else {
            return self
        }
        do {
            try handle.write(contentsOf: Data(line.encoded() + [0x0A]))
            return self
        } catch {
            Self.logger.error("cannot write the pending-wait journal: \(error, privacy: .public)")
            return .failed
        }
    }
}
