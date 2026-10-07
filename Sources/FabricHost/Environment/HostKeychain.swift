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
/// scenarios. Values are secrets: this file is on the reveal allowlist (lint L5) because it stores them.
///
/// ```swift
/// let keychain = HostKeychain(file: root.appending(path: "host-keychain.json"))
/// let custodian = KeyCustodian(backend: keychain, namespace: .testRun("host"), time: .system)
/// ```
final class HostKeychain: KeychainBackend {
    /// The items file.
    private let file: URL
    /// The lock file beside it.
    private let lockFile: URL
    /// Whether this process's view is locked.
    private let state = Mutex(KeychainLockState.unlocked)

    /// A keychain over `file`, created on the first write.
    init(file: URL) {
        self.file = file
        lockFile = file.appendingPathExtension("lock")
    }

    /// Locks or unlocks this process's view.
    func set(_ lock: KeychainLockState) {
        state.withLock { $0 = lock }
    }

    /// Reads.
    func read(_ item: KeychainItemName) -> KeychainRead {
        guard case .unlocked = state.withLock({ $0 }) else {
            return .failed(.interactionNotAllowed)
        }
        let outcome: LockedOutcome<KeychainRead> = locked { items in
            guard let value = items[ItemKey(item)] else {
                return .keep(.failed(.itemNotFound))
            }
            return .keep(.found(SecretBytes(value)))
        }
        switch outcome {
        case .answered(let read): return read
        case .unreadable: return .failed(.notAvailable)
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

    /// Runs a mutation under this view's lock state and the file lock.
    private func mutate(_ body: (inout [ItemKey: [UInt8]]) -> KeychainEdit<KeychainStatus>) -> KeychainStatus {
        guard case .unlocked = state.withLock({ $0 }) else {
            return .interactionNotAllowed
        }
        switch locked(body) {
        case .answered(let status): return status
        case .unreadable: return .notAvailable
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
                let hex = try? entry.decode(String.self, at: "value"), let value = HexText.bytes(of: hex)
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
            ["service": .string(entry.key.service), "account": .string(entry.key.account), "value": .string(HexText.text(of: entry.value))]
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
