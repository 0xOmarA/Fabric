package import FabricCore
internal import FabricJSON
package import Foundation

/// The keychain of a test run: generic-password items in one JSON file of the run's data root (`fileName`), with the
/// system's add, update, read and delete semantics, so the sealing keys, pending logouts and the agent-access grant
/// anchor of a test run never reach the owner's login keychain, never change its search list and never raise
/// SecurityAgent. A suite bundle whose launch names a test run (`FABRIC_KEYCHAIN_RUN`) uses it (`ProcessKeychain`), so
/// the acceptance runner's bundles keep every secret in the run's root and remove them with it. The file has the format
/// and name of the keychain file a `FabricHost` keeps in a test root, so the bundled roles of the `gui` suite read the
/// items a host wrote at sign-in. Production keeps the login keychain (`SystemKeychain`).
///
/// Every operation takes an exclusive `flock` on `<file>.lock`, reads the whole file and replaces it with a rename
/// (`KeychainItemsFile`), so processes sharing the file see one keychain and one killed mid-write leaves the old or the
/// new file. A file that cannot be locked, read or written answers `errSecNotAvailable`, a transient unavailability.
/// Values are secrets: this file is on the reveal allowlist (lint L5) because it stores them.
///
/// ```swift
/// let keychain = RunKeychain(root: paths.root)
/// let custodian = KeyCustodian(backend: keychain, namespace: .testRun("host"), time: time)
/// ```
package final class RunKeychain: KeychainBackend {
    /// The file's name in the run's data root, the one `FabricHost` has always kept its keychain in.
    package static let fileName = "host-keychain.json"

    /// The items file.
    private let items: KeychainItemsFile

    /// The keychain of the run whose data root is `root`.
    package convenience init(root: URL) {
        self.init(file: root.appending(path: Self.fileName, directoryHint: .notDirectory))
    }

    /// The keychain over `file`, created on the first write.
    package init(file: URL) {
        items = KeychainItemsFile(file: file)
    }

    /// Reads the item from the file.
    package func read(_ item: KeychainItemName) -> KeychainRead {
        let outcome: KeychainItemsOutcome<KeychainRead> = items.locked { items in
            guard let value = items[item] else {
                return .keep(.failed(.itemNotFound))
            }
            return .keep(.found(SecretBytes(value)))
        }
        switch outcome {
        case .answered(let read): return read
        case .unreadable, .refused: return .failed(.notAvailable)
        }
    }

    /// Adds without replacing.
    package func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        status {
            items.locked { items in
                guard items[item] == nil else {
                    return .keep(.duplicateItem)
                }
                items[item] = value.withSecretBytes { $0 }
                return .write(.success)
            }
        }
    }

    /// Replaces an existing item.
    package func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        status {
            items.locked { items in
                guard items[item] != nil else {
                    return .keep(.itemNotFound)
                }
                items[item] = value.withSecretBytes { $0 }
                return .write(.success)
            }
        }
    }

    /// Deletes.
    package func delete(_ item: KeychainItemName) -> KeychainStatus {
        status {
            items.locked { items in
                guard items.removeValue(forKey: item) != nil else {
                    return .keep(.itemNotFound)
                }
                return .write(.success)
            }
        }
    }

    /// Writes an item as account creation leaves it, replacing any value: how a test seeds a run's root.
    package func place(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        status {
            items.locked { items in
                items[item] = value.withSecretBytes { $0 }
                return .write(.success)
            }
        }
    }

    /// The status of a locked operation; `errSecNotAvailable` when the file could not be used.
    private func status(_ operation: () -> KeychainItemsOutcome<KeychainStatus>) -> KeychainStatus {
        switch operation() {
        case .answered(let status): return status
        case .unreadable, .refused: return .notAvailable
        }
    }
}

/// The items file of a run keychain: `{"items": [{"service", "account", "value": hex}]}`, read and replaced whole under
/// an exclusive `flock` of `<file>.lock` (`RunKeychain`).
package struct KeychainItemsFile: Sendable {
    /// The items file.
    package let file: URL
    /// The lock file beside it.
    private let lockFile: URL

    /// The items file `file`, created on the first write.
    package init(file: URL) {
        self.file = file
        lockFile = file.appendingPathExtension("lock")
    }

    /// Runs `body` over the items under the exclusive file lock and writes them back when it asks to. `admit`, asked
    /// under the lock before the file is read, can refuse the operation (a host whose crash world died).
    package func locked<Answer>(
        admit: () -> Bool = { true }, _ body: (inout [KeychainItemName: [UInt8]]) -> KeychainItemsEdit<Answer>
    ) -> KeychainItemsOutcome<Answer> {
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
        guard admit() else {
            return .refused
        }
        guard var items = Self.read(file) else {
            return .unreadable
        }
        switch body(&items) {
        case .keep(let answer):
            return .answered(answer)
        case .write(let answer):
            guard Self.write(items, to: file) else {
                return .unreadable
            }
            return .answered(answer)
        }
    }

    /// The items in `file`; empty when it does not exist yet, `nil` when it cannot be read or parsed.
    private static func read(_ file: URL) -> [KeychainItemName: [UInt8]]? {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return [:]
        }
        guard let data = try? Data(contentsOf: file), let document = try? JSONDocument.parse(data),
            let entries = try? document.root.member("items").elements()
        else {
            return nil
        }
        var items: [KeychainItemName: [UInt8]] = [:]
        for entry in entries {
            guard let service = try? entry.decode(String.self, at: "service"), let account = try? entry.decode(String.self, at: "account"),
                let hex = try? entry.decode(String.self, at: "value"), let value = ItemHex.bytes(of: hex)
            else {
                return nil
            }
            items[KeychainItemName(service: service, label: account)] = value
        }
        return items
    }

    /// Replaces `file` with `items` through a rename; `false` when it cannot be written.
    private static func write(_ items: [KeychainItemName: [UInt8]], to file: URL) -> Bool {
        let entries: [JSONValue] = items.sorted { ($0.key.service, $0.key.account) < ($1.key.service, $1.key.account) }.map { entry in
            ["service": .string(entry.key.service), "account": .string(entry.key.account), "value": .string(ItemHex.text(of: entry.value))]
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

/// Lower-case hexadecimal text of an item's value, the form the items file keeps it in.
private enum ItemHex {
    /// The digits of `bytes`, two per byte.
    static func text(of bytes: [UInt8]) -> String {
        bytes.map { byte in
            let digits = String(byte, radix: 16)
            return byte < 16 ? "0" + digits : digits
        }.joined()
    }

    /// The bytes of `text`, or `nil` when it has an odd length or a character that is not a hex digit.
    static func bytes(of text: String) -> [UInt8]? {
        let digits = Array(text.utf8)
        guard digits.count.isMultiple(of: 2) else {
            return nil
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(digits.count / 2)
        var index = 0
        while index < digits.count {
            guard let high = value(of: digits[index]), let low = value(of: digits[index + 1]) else {
                return nil
            }
            bytes.append(high << 4 | low)
            index += 2
        }
        return bytes
    }

    /// The value of one hex digit.
    private static func value(of digit: UInt8) -> UInt8? {
        switch digit {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): digit - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): digit - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): digit - UInt8(ascii: "A") + 10
        default: nil
        }
    }
}

/// What one operation does to the items file.
package enum KeychainItemsEdit<Answer> {
    /// Leaves the file as it is and answers.
    case keep(Answer)
    /// Writes the edited items back, then answers.
    case write(Answer)
}

/// What one locked operation on the items file produced.
package enum KeychainItemsOutcome<Answer> {
    /// The operation's answer.
    case answered(Answer)
    /// The file could not be locked, read or written.
    case unreadable
    /// The caller's admission check refused the operation under the lock; the file was not touched.
    case refused
}

/// The keychain a role keeps its secrets in: the run's keychain file in the data root for a test run's namespace
/// (`KeychainNamespace.testRun`, which only suite bundles take), the login keychain (`SystemKeychain`) for a channel's.
/// A test copy is never given the login keychain: asked for a channel's namespace, it is refused.
///
/// ```swift
/// let backend = try ProcessKeychain.backend(for: options.namespace, paths: paths, mark: SuiteMark(bundle: bundle))
/// ```
package enum ProcessKeychain {
    /// The backend of a role of a bundle marked `mark`, running on `paths` under `namespace`; a test copy asking for a
    /// channel's namespace is refused with `SuiteRefusal.channelKeychain`.
    package static func backend(for namespace: KeychainNamespace, paths: FabricPaths, mark: SuiteMark) throws(SuiteRefusal) -> any KeychainBackend {
        switch (namespace.isTestRun, mark) {
        case (true, _): RunKeychain(root: paths.root)
        case (false, .production): SystemKeychain()
        case (false, .suite): throw .channelKeychain
        }
    }
}
