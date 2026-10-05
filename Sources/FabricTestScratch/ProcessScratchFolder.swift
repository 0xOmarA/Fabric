package import Foundation
internal import Synchronization

/// The folder one test process owns under the scratch root, guarded by a lock the process holds until it exits.
///
/// Layout of a root:
///
/// ```
/// <root>/<pid>-<random>.lock   flock held by the owning process for its whole life
/// <root>/<pid>-<random>/       the process's folder; scope folders live inside it
/// ```
///
/// Claiming creates the lock file under a hidden staging name, locks it, and only then renames it into place
/// and creates the folder. A sweep (`ScratchSweep`) treats every lock it can take as abandoned and deletes the
/// folder and the lock, so the rename is what makes a claim safe: a sweep that took a staging lock before its
/// creator did deletes the staging file, the creator's rename then fails, and the creator starts over under a
/// new name instead of using a folder nobody guards. A folder therefore exists only while its lock file exists.
package final class ProcessScratchFolder: Sendable {
    /// The root this folder belongs to.
    package let root: URL
    /// The entry name shared by the folder and its lock file, `<pid>-<random>`.
    package let name: String
    /// The process's folder.
    package let folder: URL
    /// The lock file held for the life of the process.
    package let lockFile: URL
    /// The open lock file; closing it releases the lock.
    private let handle: FileHandle
    /// Numbers the folders made in this process, so concurrent scopes never pick the same name.
    private let counter = Atomic<UInt64>(0)
    /// Whether `release` already ran, so a second call (an explicit one, then the one at exit) does nothing.
    private let released = Mutex(false)

    /// A claimed folder; only `claim` creates one.
    private init(root: URL, name: String, handle: FileHandle) {
        self.root = root
        self.name = name
        self.folder = root.appending(path: name, directoryHint: .isDirectory)
        self.lockFile = root.appending(path: "\(name).lock", directoryHint: .notDirectory)
        self.handle = handle
    }

    /// How many times a claim starts over after losing a race with a sweep before giving up.
    private static let claimAttempts = 8

    /// Claims a new process folder in `root`, creating the root when it is missing.
    package static func claim(in root: URL) throws(ScratchFailure) -> ProcessScratchFolder {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            throw .folderUnavailable(root, ScratchSystemError(error))
        }
        for _ in 0..<claimAttempts {
            switch try attemptClaim(in: root, name: freshName()) {
            case .claimed(let folder): return folder
            case .lostRace: continue
            }
        }
        throw .processFolderContended(root)
    }

    /// One claim under `name`: stage, lock, rename into place, create the folder.
    private static func attemptClaim(in root: URL, name: String) throws(ScratchFailure) -> ClaimAttempt {
        let staging = root.appending(path: ".\(name).lock-new", directoryHint: .notDirectory)
        let handle: FileHandle
        do throws(ScratchLock.CreateFailure) {
            handle = try ScratchLock.create(staging)
        } catch {
            switch error {
            case .exists: return .lostRace
            case .failed(let cause): throw .lockUnavailable(staging, cause)
            }
        }
        switch ScratchLock.tryLock(handle) {
        case .locked: break
        case .held:
            try? handle.close()
            return .lostRace
        case .failed(let cause):
            try? handle.close()
            try? FileManager.default.removeItem(at: staging)
            throw .lockUnavailable(staging, cause)
        }
        let claimed = ProcessScratchFolder(root: root, name: name, handle: handle)
        do {
            try FileManager.default.moveItem(at: staging, to: claimed.lockFile)
        } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
            ScratchLock.release(handle)
            return .lostRace
        } catch {
            ScratchLock.release(handle)
            throw .lockUnavailable(claimed.lockFile, ScratchSystemError(error))
        }
        do {
            try FileManager.default.createDirectory(at: claimed.folder, withIntermediateDirectories: false)
        } catch {
            claimed.release()
            throw .folderUnavailable(claimed.folder, ScratchSystemError(error))
        }
        return .claimed(claimed)
    }

    /// A name no other process of this machine uses: the pid, which no live process shares, and a random part,
    /// so a folder a dead process with a recycled pid left behind never collides.
    private static func freshName() -> String {
        ProcessEntryName.make(
            process: ProcessInfo.processInfo.processIdentifier, random: UInt32.random(in: 0...UInt32.max))
    }

    /// Creates a new folder inside `parent` named after `label` and a number unique in this process.
    ///
    /// The label is reduced to one safe path component (`ScratchName`), so a test name with slashes,
    /// parentheses or spaces still yields a single readable folder.
    package func makeFolder(labelled label: String, in parent: URL) throws(ScratchFailure) -> URL {
        let base = ScratchName.component(of: label)
        while true {
            let number = counter.add(1, ordering: .relaxed).newValue
            let candidate = parent.appending(path: "\(base)-\(number)", directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
                return candidate
            } catch CocoaError.fileWriteFileExists {
                continue
            } catch {
                throw .folderUnavailable(candidate, ScratchSystemError(error))
            }
        }
    }

    /// Deletes the folder and its lock file and releases the lock; later calls do nothing.
    ///
    /// The folder goes first, so a crash halfway leaves at most a lock file, which the next sweep removes.
    package func release() {
        let first = released.withLock { done in
            defer { done = true }
            return !done
        }
        guard first else {
            return
        }
        ScratchLog.remove(folder, what: "process scratch folder")
        ScratchLog.remove(lockFile, what: "process scratch lock")
        ScratchLock.release(handle)
    }

    /// The result of one claim attempt.
    private enum ClaimAttempt {
        /// The folder is claimed and locked.
        case claimed(ProcessScratchFolder)
        /// A sweep or a name collision got in the way; try again under a new name.
        case lostRace
    }
}

/// The names of the entries the facility itself creates in a root, `<pid>-<8 lowercase hex digits>`.
///
/// A sweep deletes only entries named this way (the folder, `<name>.lock` and `.<name>.lock-new`). The root can be
/// any folder `FABRIC_TEST_SCRATCH_ROOT` names, also one shared with other tools (`.build` itself, a home folder),
/// so everything else in it, `debug/`, `checkouts/` or a `build.lock` of another tool, is never the facility's to
/// delete, whether or not a lock file of the same name exists.
enum ProcessEntryName {
    /// The number of hexadecimal digits of the random part.
    static let randomDigits = 8

    /// The entry name of process `process` with random part `random`.
    static func make(process: Int32, random: UInt32) -> String {
        let digits = String(random, radix: 16)
        return "\(process)-\(String(repeating: "0", count: randomDigits - digits.count))\(digits)"
    }

    /// Whether `name` is an entry name the facility creates: decimal digits, `-`, eight lowercase hex digits.
    static func matches(_ name: some StringProtocol) -> Bool {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return false
        }
        let process = parts[0].unicodeScalars
        let random = parts[1].unicodeScalars
        return !process.isEmpty && process.allSatisfy { ("0"..."9").contains($0) }
            && random.count == randomDigits && random.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }
}

/// Folder names derived from labels such as test names.
enum ScratchName {
    /// The longest label part of a folder name, so paths stay short enough for Unix socket addresses
    /// (104 bytes) that tests create inside scope folders.
    static let maximumLength = 40

    /// `label` as one path component: ASCII letters, digits, `-`, `_` and `.` are kept, everything else becomes
    /// `-`, a leading `.` becomes `-` (no hidden folders), and an empty result becomes `scratch`.
    static func component(of label: String) -> String {
        var characters = label.unicodeScalars.prefix(maximumLength).map { scalar -> Character in
            switch scalar {
            case "a"..."z", "A"..."Z", "0"..."9", "-", "_", ".": Character(scalar)
            default: "-"
            }
        }
        if characters.first == "." {
            characters[0] = "-"
        }
        return characters.isEmpty ? "scratch" : String(characters)
    }
}
