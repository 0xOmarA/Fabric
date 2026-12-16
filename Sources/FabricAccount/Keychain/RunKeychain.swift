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
/// Every operation takes an exclusive `flock` on `<file>.lock`, reads the whole file and replaces it with a rename,
/// so processes sharing the file see one keychain and one killed mid-write leaves the old or the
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

    /// Per-run items shared by all simulated processes.
    private let file: URL
    /// The lock stays on a separate inode when an atomic save replaces the data file.
    private let lockFile: URL
    /// Checks the caller's lifetime inside the lock.
    private let admit: @Sendable () -> Bool

    /// The run's keychain. Check admission after acquiring the lock as a test host can die while waiting for it.
    package init(root: URL, admit: @escaping @Sendable () -> Bool = { true }) {
        file = root.appending(path: Self.fileName, directoryHint: .notDirectory)
        self.lockFile = file.appendingPathExtension("lock")
        self.admit = admit
    }

    /// Reads the item from the file.
    package func read(_ item: KeychainItemName) -> KeychainRead {
        locked(unavailable: .failed(.notAvailable)) { items in
            guard let value = items[item] else {
                return .keep(.failed(.itemNotFound))
            }
            return .keep(.found(SecretBytes(value)))
        }
    }

    /// Adds without replacing.
    package func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        locked(unavailable: .notAvailable) { items in
            guard items[item] == nil else {
                return .keep(.duplicateItem)
            }
            items[item] = value.withSecretBytes { $0 }
            return .write(.success)
        }
    }

    /// Replaces an existing item.
    package func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        locked(unavailable: .notAvailable) { items in
            guard items[item] != nil else {
                return .keep(.itemNotFound)
            }
            items[item] = value.withSecretBytes { $0 }
            return .write(.success)
        }
    }

    /// Deletes.
    package func delete(_ item: KeychainItemName) -> KeychainStatus {
        locked(unavailable: .notAvailable) { items in
            guard items.removeValue(forKey: item) != nil else {
                return .keep(.itemNotFound)
            }
            return .write(.success)
        }
    }

    /// Writes an item as account creation leaves it, replacing any value: how a test seeds a run's root.
    package func place(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        locked(unavailable: .notAvailable) { items in
            items[item] = value.withSecretBytes { $0 }
            return .write(.success)
        }
    }

    /// The reply and whether it depends on a successful save.
    private enum Edit<Answer> {
        /// A read or a rejected edit leaves the data file untouched.
        case keep(Answer)
        /// Return after the data file has been written successfully.
        case write(Answer)
    }

    /// A transaction on the test file. Keep a failed edit entirely off disk.
    private func locked<Answer>(
        unavailable: Answer, _ body: (inout [KeychainItemName: [UInt8]]) -> Edit<Answer>
    ) -> Answer {
        let directory = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: lockFile.path(percentEncoded: false)) {
            _ = FileManager.default.createFile(atPath: lockFile.path(percentEncoded: false), contents: Data(), attributes: [.posixPermissions: 0o600])
        }
        guard let handle = FileHandle(forUpdatingAtPath: lockFile.path(percentEncoded: false)) else {
            return unavailable
        }
        defer { try? handle.close() }
        _ = fcntl(handle.fileDescriptor, F_SETFD, FD_CLOEXEC)
        while flock(handle.fileDescriptor, LOCK_EX) != 0 {
            guard errno == EINTR else {
                return unavailable
            }
        }
        defer { _ = flock(handle.fileDescriptor, LOCK_UN) }
        guard admit(), var items = Self.read(file) else {
            return unavailable
        }
        switch body(&items) {
        case .keep(let answer):
            return answer
        case .write(let answer):
            return Self.write(items, to: file) ? answer : unavailable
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
                let hex = try? entry.decode(String.self, at: "value"), let value = Hexadecimal.decode(hex, allowingUppercase: true)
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
