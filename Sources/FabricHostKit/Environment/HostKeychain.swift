internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import Foundation
internal import Synchronization

/// The keychain every host of one test root shares: generic-password items in one JSON file beside the stores, with
/// the system's add, update, read and delete semantics, so the custody check, the sealing-key reads and the custody
/// mirror of every host process see one Keychain as the roles of the one bundle do (EI 1.6, 1.7).
///
/// No test touches the login keychain (backbone 1.5): the system keychain answers only in the opt-in `keychain`
/// suite. Each operation takes an exclusive `flock` on `<file>.lock`, reads the whole file, and replaces it with a
/// rename, so a host killed in the middle leaves either the old or the new file. A host can also lock its own view
/// (`lock()`), which answers `errSecInteractionNotAllowed` like a locked login keychain, for the unavailable-key
/// scenarios, or make its reads wait for the user (`awaitingUser`), as a login keychain does while its access dialog is
/// shown: every read then blocks on its item's own thread, after a `keychain` event `{"waiting": <account>}`, until the
/// view is unlocked (the read answers) or locked (it answers `errSecInteractionNotAllowed`). A read with an unbounded
/// deadline (a creation's custody check, EI 1.9) is held there, so a test can hold a sign-in right after its binding
/// transaction (PLAN W12.5 build note a). Values are secrets: this file is on the reveal allowlist (lint L5) because it
/// stores them.
///
/// The file outlives the processes that use it, so a keychain built for a crash world (a `HostRig` member's,
/// docs/TESTING.md 2 "Crash injection") refuses every call of that world once it is dead, as a process that died
/// reads and writes nothing more: the call answers "not available" and the file is untouched. The check is made under
/// the file lock, so a write either landed before the death or never lands. A lane runs on its own thread, where the
/// task-local scope is gone, so the world is the one the keychain was built in.
///
/// ```swift
/// let keychain = HostKeychain(file: root.appending(path: "host-keychain.json"), output: output)
/// let custodian = KeyCustodian(backend: keychain, namespace: .testRun("host"), time: .system)
/// ```
final class HostKeychain: KeychainBackend {
    /// The items file.
    private let file: URL
    /// The lock file beside it.
    private let lockFile: URL
    /// Whether this process's view answers, and the reads waiting for the user.
    private let state = Mutex(KeychainView(lock: .unlocked, waiting: []))
    /// Where a read that starts waiting is reported.
    private let output: HostOutput
    /// The crash world whose incarnation uses this keychain, absent for a process of its own (which the kernel ends).
    private let world: CrashScope?

    /// A keychain over `file`, created on the first write, reporting waiting reads to `output`; every call of
    /// `world`'s incarnation is refused once that world is dead.
    init(file: URL, output: HostOutput, world: CrashScope? = nil) {
        self.file = file
        lockFile = file.appendingPathExtension("lock")
        self.output = output
        self.world = world
    }

    /// Locks, unlocks or holds this process's view; every read waiting for the user re-reads the new state.
    func set(_ lock: KeychainLockState) {
        let released = state.withLock { view in
            view.lock = lock
            let waiting = view.waiting
            view.waiting = []
            return waiting
        }
        for read in released {
            read.signal()
        }
    }

    /// Lets every read waiting for the user go once this keychain's crash world is dead (a dead process's dialog goes
    /// with it): each one then answers "not available", and its lane ends. A read that starts later finds the world dead
    /// under the same lock, so none is left waiting.
    func releaseReadsOfDeadWorld() {
        let released = state.withLock { view in
            let waiting = view.waiting
            view.waiting = []
            return waiting
        }
        for read in released {
            read.signal()
        }
    }

    /// Reads, waiting while the view waits for the user.
    func read(_ item: KeychainItemName) -> KeychainRead {
        while true {
            let gate = DispatchSemaphore(value: 0)
            let world = world
            let turn = state.withLock { view -> ReadTurn in
                if let world, world.life != .alive {
                    return .worldDead
                }
                if case .awaitingUser = view.lock {
                    view.waiting.append(gate)
                }
                return .view(view.lock)
            }
            switch turn {
            case .worldDead:
                return .failed(.notAvailable)
            case .view(.unlocked):
                return answer(item)
            case .view(.locked):
                return .failed(.interactionNotAllowed)
            case .view(.awaitingUser):
                output.event("keychain", JSONObject(members: [JSONObject.Member(key: "waiting", value: .string(item.account))]))
                gate.wait()
            }
        }
    }

    /// Reads the item from the file.
    private func answer(_ item: KeychainItemName) -> KeychainRead {
        let outcome: LockedOutcome<KeychainRead> = locked { items in
            guard let value = items[ItemKey(item)] else {
                return .keep(.failed(.itemNotFound))
            }
            return .keep(.found(SecretBytes(value)))
        }
        switch outcome {
        case .answered(let read): return read
        case .unreadable, .worldDead: return .failed(.notAvailable)
        }
    }

    /// Adds without replacing.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        mutate { items in
            guard items[ItemKey(item)] == nil else {
                return .keep(.duplicateItem)
            }
            items[ItemKey(item)] = value.withSecretBytes { $0 }
            return .write(.success)
        }
    }

    /// Replaces an existing item.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        mutate { items in
            guard items[ItemKey(item)] != nil else {
                return .keep(.itemNotFound)
            }
            items[ItemKey(item)] = value.withSecretBytes { $0 }
            return .write(.success)
        }
    }

    /// Deletes.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        mutate { items in
            guard items.removeValue(forKey: ItemKey(item)) != nil else {
                return .keep(.itemNotFound)
            }
            return .write(.success)
        }
    }

    /// Writes an item as account creation leaves it, replacing any value (provisioning).
    func place(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        mutate { items in
            items[ItemKey(item)] = value.withSecretBytes { $0 }
            return .write(.success)
        }
    }

    /// Runs a mutation under this view's lock state and the file lock; a view waiting for the user still writes, as a
    /// login keychain whose read dialog is shown still takes the items its owner adds and deletes.
    private func mutate(_ body: (inout [ItemKey: [UInt8]]) -> KeychainEdit<KeychainStatus>) -> KeychainStatus {
        switch state.withLock({ $0.lock }) {
        case .unlocked, .awaitingUser: return written(body)
        case .locked: return .interactionNotAllowed
        }
    }

    /// Runs a mutation under the file lock.
    private func written(_ body: (inout [ItemKey: [UInt8]]) -> KeychainEdit<KeychainStatus>) -> KeychainStatus {
        switch locked(body) {
        case .answered(let status): return status
        case .unreadable, .worldDead: return .notAvailable
        }
    }

    /// Runs `body` over the items under the exclusive file lock and writes them back when it asks to.
    private func locked<Answer>(_ body: (inout [ItemKey: [UInt8]]) -> KeychainEdit<Answer>) -> LockedOutcome<Answer> {
        let directory = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: lockFile.path(percentEncoded: false)) {
            _ = FileManager.default.createFile(atPath: lockFile.path(percentEncoded: false), contents: Data(), attributes: [.posixPermissions: 0o600])
        }
        guard let handle = FileHandle(forUpdatingAtPath: lockFile.path(percentEncoded: false)) else {
            return .unreadable
        }
        defer { try? handle.close() }
        _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
        while flock(handle.fileDescriptor, LOCK_EX) != 0 {
            guard errno == EINTR else {
                return .unreadable
            }
        }
        defer { _ = flock(handle.fileDescriptor, LOCK_UN) }
        if let world, world.life != .alive {
            return .worldDead
        }
        guard var items = KeychainFile.read(file) else {
            return .unreadable
        }
        switch body(&items) {
        case .keep(let answer):
            return .answered(answer)
        case .write(let answer):
            guard KeychainFile.write(items, to: file) else {
                return .unreadable
            }
            return .answered(answer)
        }
    }
}

/// Whether a host's view of the shared keychain answers.
enum KeychainLockState: Sendable, Equatable {
    /// Answers.
    case unlocked
    /// Answers `errSecInteractionNotAllowed`, like a locked login keychain.
    case locked
    /// Reads wait, like a login keychain whose access dialog waits for the user; writes answer.
    case awaitingUser
}

/// A host's view of the keychain: its state and the reads waiting for the user to answer.
private struct KeychainView: Sendable {
    /// The state.
    var lock: KeychainLockState
    /// One gate per waiting read, signalled when the state changes.
    var waiting: [DispatchSemaphore]
}

/// What a read finds when it looks at its view.
private enum ReadTurn {
    /// The keychain's crash world is dead: the read answers "not available".
    case worldDead
    /// The view's state.
    case view(KeychainLockState)
}

/// What one operation does to the file.
private enum KeychainEdit<Answer> {
    /// Leaves the file as it is and answers.
    case keep(Answer)
    /// Writes the edited items back, then answers.
    case write(Answer)
}

/// What one locked operation produced.
private enum LockedOutcome<Answer> {
    /// The operation's answer.
    case answered(Answer)
    /// The file could not be locked, read or written: the keychain is not available.
    case unreadable
    /// The caller's crash world is dead: the process it stands for is gone, so the file was not touched.
    case worldDead
}

/// The identity of one item in the file.
private struct ItemKey: Hashable {
    /// `kSecAttrService`.
    let service: String
    /// `kSecAttrAccount`.
    let account: String

    /// The key of `item`.
    init(_ item: KeychainItemName) {
        service = item.service
        account = item.account
    }

    /// A key from its parts.
    init(service: String, account: String) {
        self.service = service
        self.account = account
    }
}

/// The items file: `{"items": [{"service", "account", "value": hex}]}`.
private enum KeychainFile {
    /// The items in `file`; empty when it does not exist yet, `nil` when it cannot be read or parsed.
    static func read(_ file: URL) -> [ItemKey: [UInt8]]? {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return [:]
        }
        guard let data = try? Data(contentsOf: file), let document = try? JSONDocument.parse(data),
            let entries = try? document.root.member("items").elements()
        else {
            return nil
        }
        var items: [ItemKey: [UInt8]] = [:]
        for entry in entries {
            guard let service = try? entry.decode(String.self, at: "service"), let account = try? entry.decode(String.self, at: "account"),
                let hex = try? entry.decode(String.self, at: "value"), let value = Hexadecimal.decode(hex, allowingUppercase: true)
            else {
                return nil
            }
            items[ItemKey(service: service, account: account)] = value
        }
        return items
    }

    /// Replaces `file` with `items` through a rename; `false` when it cannot be written.
    static func write(_ items: [ItemKey: [UInt8]], to file: URL) -> Bool {
        let entries: [JSONValue] = items.sorted { ($0.key.service, $0.key.account) < ($1.key.service, $1.key.account) }.map { entry in
            ["service": .string(entry.key.service), "account": .string(entry.key.account), "value": .string(Hexadecimal.encode(entry.value))]
        }
        let document: JSONValue = ["items": .array(entries)]
        let staged = file.appendingPathExtension("writing")
        do {
            try Data(document.encoded()).write(to: staged)
        } catch {
            return false
        }
        do {
            if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                _ = try FileManager.default.replaceItemAt(file, withItemAt: staged)
            } else {
                try FileManager.default.moveItem(at: staged, to: file)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: staged)
            return false
        }
    }
}
