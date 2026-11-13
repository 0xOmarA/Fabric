package import Foundation
internal import os

/// Removes what processes that are gone left in a scratch root.
///
/// Each process sweeps its root once, right after it claimed its own folder (`TestScratch`), so a run that was
/// killed, crashed or exited without cleaning up leaves nothing that outlives the next test process. A sweep
/// deletes only entries whose lock it can take, which no live process allows, so parallel `swift test`
/// processes, exit-test children and several checkouts' runs sharing one root never delete each other's live
/// folders. It looks only at entries named the way the facility names them (`ProcessEntryName`), so a root that
/// other tools share keeps everything else.
package enum ScratchSweep {
    /// Sweeps `root`: every process lock file it can lock is abandoned, and its folder and the lock file are
    /// deleted; staging lock files of interrupted claims and process folders whose lock file is gone are deleted
    /// too. Entries with any other name are never touched.
    package static func run(in root: URL) -> SweepReport {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))
        } catch {
            ScratchLog.logger.error(
                "could not list the scratch root \(root.path(percentEncoded: false), privacy: .private): \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)"
            )
            return SweepReport(entries: [])
        }
        let entries = names.sorted().compactMap { name -> SweepEntry? in
            switch ProcessEntry(fileName: name) {
            case .lock(let owner), .staging(let owner):
                SweepEntry(name: owner, outcome: reclaim(lock: name, owner: owner, in: root))
            case .folder:
                orphan(name, in: root).map { SweepEntry(name: name, outcome: $0) }
            case .foreign:
                nil
            }
        }
        return SweepReport(entries: entries)
    }


    /// Deletes the folder `owner` and the lock file `lock` when the lock can be taken.
    private static func reclaim(lock: String, owner: String, in root: URL) -> SweepOutcome {
        let lockURL = root.appending(path: lock, directoryHint: .notDirectory)
        let handle: FileHandle
        do throws(ScratchLock.OpenFailure) {
            handle = try ScratchLock.open(lockURL)
        } catch {
            switch error {
            case .vanished: return .vanished
            case .failed(let cause): return .failed(cause)
            }
        }
        switch ScratchLock.tryLock(handle) {
        case .held:
            try? handle.close()
            return .kept
        case .failed(let cause):
            try? handle.close()
            return .failed(cause)
        case .locked:
            defer { ScratchLock.release(handle) }
            let folder = root.appending(path: owner, directoryHint: .isDirectory)
            switch (delete(folder), delete(lockURL)) {
            case (.none, .none): return .removed
            case (.some(let cause), _), (.none, .some(let cause)): return .failed(cause)
            }
        }
    }

    /// Deletes a folder of the root whose lock file no longer exists, which only a sweep or an owner that
    /// stopped halfway through its cleanup leaves: a claim creates the lock file before the folder.
    ///
    /// The lock file is looked for after the listing, so a folder that appears with its lock while the root is
    /// being listed is never taken for an orphan.
    private static func orphan(_ name: String, in root: URL) -> SweepOutcome? {
        let entry = root.appending(path: name, directoryHint: .isDirectory)
        let lock = root.appending(path: "\(name)\(ProcessEntry.lockSuffix)", directoryHint: .notDirectory)
        guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
            !FileManager.default.fileExists(atPath: lock.path(percentEncoded: false))
        else {
            return nil
        }
        return delete(entry).map(SweepOutcome.failed) ?? .removed
    }

    /// Deletes `url`; an entry that is already gone counts as deleted.
    private static func delete(_ url: URL) -> ScratchSystemError? {
        do {
            try FileManager.default.removeItem(at: url)
            return nil
        } catch CocoaError.fileNoSuchFile {
            return nil
        } catch {
            ScratchLog.logger.error(
                "could not delete the abandoned scratch entry \(url.path(percentEncoded: false), privacy: .private): \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)"
            )
            return ScratchSystemError(error)
        }
    }
}

/// What an entry of a scratch root is, judged by its name alone.
enum ProcessEntry: Equatable {
    /// `<name>.lock`, the lock file of process entry `<name>`.
    case lock(owner: String)
    /// `.<name>.lock-new`, the lock file of a claim of `<name>` that is not finished yet.
    case staging(owner: String)
    /// `<name>`, possibly a process folder.
    case folder
    /// Anything else: not the facility's.
    case foreign

    /// The suffix of a process folder's lock file.
    static let lockSuffix = ".lock"
    /// The suffix of a lock file that is still being claimed (hidden, `.<name>.lock-new`).
    static let stagingSuffix = ".lock-new"

    /// Classifies the root entry `fileName`; the part before the suffix must be a `ProcessEntryName`.
    init(fileName: String) {
        if fileName.hasPrefix("."), fileName.hasSuffix(Self.stagingSuffix) {
            let owner = String(fileName.dropFirst().dropLast(Self.stagingSuffix.count))
            self = ProcessEntryName.matches(owner) ? .staging(owner: owner) : .foreign
        } else if fileName.hasSuffix(Self.lockSuffix) {
            let owner = String(fileName.dropLast(Self.lockSuffix.count))
            self = ProcessEntryName.matches(owner) ? .lock(owner: owner) : .foreign
        } else {
            self = ProcessEntryName.matches(fileName) ? .folder : .foreign
        }
    }
}

/// What one sweep did, entry by entry, for diagnostics and the facility's own tests.
package struct SweepReport: Sendable, Equatable {
    /// One line per process entry the sweep looked at, in name order.
    package let entries: [SweepEntry]

    /// The names of the process folders the sweep deleted.
    package var removed: [String] { entries.filter { $0.outcome == .removed }.map(\.name) }

    /// The names of the process folders the sweep left because their process is alive.
    package var kept: [String] { entries.filter { $0.outcome == .kept }.map(\.name) }
}

/// One process entry of a sweep.
package struct SweepEntry: Sendable, Equatable {
    /// The process folder's name, `<pid>-<random>`.
    package let name: String
    /// What the sweep did with it.
    package let outcome: SweepOutcome
}

/// What a sweep did with one process entry.
package enum SweepOutcome: Sendable, Equatable {
    /// The lock was free: the folder and lock file are deleted.
    case removed
    /// The lock is held by a live process: nothing was touched.
    case kept
    /// The lock file disappeared before the sweep could open it (its owner or another sweep removed it).
    case vanished
    /// Opening, locking or deleting failed; the next sweep tries again.
    case failed(ScratchSystemError)
}
