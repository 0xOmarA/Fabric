internal import FabricCore
internal import FabricJSON
package import Foundation

/// Template databases built once per run and cloned for every server.
///
/// A fresh tuwunel database takes about a second to create (RocksDB setup, admin room); an APFS clone of a
/// finished one takes milliseconds, so the first server of a (server name, admin room) pair builds the template and
/// every later one, concurrent or not, waits for it or reuses it (ES 1.13.1). Within a process the store's actor lets
/// one caller build per key; across the processes that share a run folder (a runner's `FABRIC_RUN_DIR`, an exit-test
/// child) an exclusive `flock` on `templates/<key>.lock` does, and a template counts as built only once its operator
/// manifest is written, so the second process reuses the first one's template and a folder a killed builder left
/// half done is built again.
package actor TemplateStore {
    /// The store of this process.
    package static let shared = TemplateStore()

    /// Templates by key.
    private var entries: [String: Entry] = [:]

    /// A template that is being built or is ready.
    private enum Entry {
        /// A caller is building it; others wait here.
        case building(waiters: [TrackedResumer<URL, HarnessFailure>])
        /// The finished database folder.
        case ready(URL)
    }

    /// An empty store.
    package init() {}

    /// The template of `configuration` in the run folder of `environment`, built now under the run folder's lock when
    /// no process has built it yet.
    package func template(
        for configuration: ServerConfiguration, environment: HarnessEnvironment
    ) async throws(HarnessFailure) -> Template {
        let templates = try HarnessPool.createDirectory(
            try environment.runDirectory().appending(path: "templates", directoryHint: .isDirectory))
        let folder = templates.appending(path: configuration.templateKey, directoryHint: .isDirectory)
        let builder = TemplateBuilder(environment: environment, launcher: TuwunelLauncher(environment: environment))
        let ready = try await template(key: folder.path(percentEncoded: false)) { () async throws(HarnessFailure) -> URL in
            let lock = try await RunFolderLock.acquire(templates.appending(path: "\(configuration.templateKey).lock"))
            defer { lock.release() }
            if TemplateManifest.exists(in: folder) {
                return folder
            }
            try builder.discardPartial(folder)
            try await builder.build(for: configuration, into: folder)
            return folder
        }
        return try TemplateManifest.read(from: ready)
    }

    /// The folder of template `key`, built by `build` when no caller has built it yet.
    ///
    /// Only one `build` runs per key; callers that arrive meanwhile wait for its result, and a failed build is
    /// forgotten so the next caller may try again.
    package func template(
        key: String, build: () async throws(HarnessFailure) -> URL
    ) async throws(HarnessFailure) -> URL {
        switch entries[key] {
        case .ready(let url):
            return url
        case .building:
            return try await ExternalWait.wait(on: "harness.template") { (resumer: TrackedResumer<URL, HarnessFailure>) in
                guard case .building(var waiters) = entries[key] else {
                    _ = resumer.resume(throwing: .cancelled(what: "template \(key), whose build ended while the caller arrived"))
                    return
                }
                waiters.append(resumer)
                entries[key] = .building(waiters: waiters)
            }
        case .none:
            entries[key] = .building(waiters: [])
            let result: Result<URL, HarnessFailure>
            do {
                result = .success(try await build())
            } catch {
                result = .failure(error)
            }
            finish(key: key, with: result)
            return try result.get()
        }
    }

    /// Records the outcome of a build and wakes its waiters.
    private func finish(key: String, with result: Result<URL, HarnessFailure>) {
        guard case .building(let waiters) = entries[key] else {
            return
        }
        switch result {
        case .success(let url): entries[key] = .ready(url)
        case .failure: entries[key] = nil
        }
        for waiter in waiters {
            _ = waiter.resume(with: result)
        }
    }
}

/// A finished template: the database to clone and the operator account registered in it.
package struct Template: Sendable, Equatable {
    /// The RocksDB folder (`templates/<key>/db`).
    package let database: URL
    /// The account the template registered first, so `grant_admin_to_first_user` made it the server's admin and, where
    /// the admin room exists, a member of it; its token stays valid in every clone.
    package let operatorAccount: TestAccount
}

/// The operator manifest beside a template database (`templates/<key>/operator.json`).
///
/// It is written last, atomically, so its presence is what marks a template as finished.
enum TemplateManifest {
    /// The manifest's file in template folder `folder`.
    static func file(in folder: URL) -> URL {
        folder.appending(path: "operator.json", directoryHint: .notDirectory)
    }

    /// Whether the template in `folder` is finished.
    static func exists(in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: file(in: folder).path(percentEncoded: false))
    }

    /// Writes the manifest naming `account` into `folder`.
    static func write(_ account: TestAccount, into folder: URL) throws(HarnessFailure) {
        let document: JSONValue = [
            "user_id": .string(account.userID.rawValue), "device_id": .string(account.deviceID.rawValue),
            "access_token": .string(account.accessToken), "password": .string(account.password),
        ]
        let target = file(in: folder)
        do {
            try Data(document.encoded()).write(to: target, options: .atomic)
        } catch {
            /* Data.write throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "write the operator manifest", path: target.path(), reason: "\(error)")
        }
    }

    /// The finished template in `folder`.
    static func read(from folder: URL) throws(HarnessFailure) -> Template {
        let source = file(in: folder)
        let bytes: Data
        do {
            bytes = try Data(contentsOf: source)
        } catch {
            /* Data(contentsOf:) throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "read the operator manifest", path: source.path(), reason: "\(error)")
        }
        do {
            let root = try JSONDocument.parse(Array(bytes)).root
            let account = TestAccount(
                userID: try root.decode(UserId.self, at: "user_id"), deviceID: try root.decode(DeviceId.self, at: "device_id"),
                accessToken: try root.decode(String.self, at: "access_token"), password: try root.decode(String.self, at: "password"))
            return Template(database: folder.appending(path: "db", directoryHint: .isDirectory), operatorAccount: account)
        } catch {
            /* JSONDecodingError or the parser's error: the file is not the manifest this type writes. */
            throw .malformed(what: "operator manifest \(source.path())", reason: "\(error)")
        }
    }
}

/// An exclusive `flock(2)` on a lock file of the run folder, held while a template is checked and built.
///
/// The file is created with an exclusive create and never replaced, so every process locks the same file; the lock
/// is released by `release` or by the death of the process. The blocking `flock` runs on a thread of its own, and the
/// caller waits at an external wait: what ends it is another process letting go.
final class RunFolderLock: Sendable {
    /// The open lock file.
    private let handle: FileHandle

    /// A lock held on `handle`.
    private init(handle: FileHandle) {
        self.handle = handle
    }

    /// Opens (creating if needed) and locks `file`, waiting while another process holds it.
    static func acquire(_ file: URL) async throws(HarnessFailure) -> RunFolderLock {
        do {
            try Data().write(to: file, options: .withoutOverwriting)
        } catch CocoaError.fileWriteFileExists {
        } catch {
            /* Data.write throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "create the template lock", path: file.path(), reason: "\(error)")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forUpdating: file)
        } catch {
            /* FileHandle throws Cocoa errors; their text is the reason. */
            throw .fileSystem(operation: "open the template lock", path: file.path(), reason: "\(error)")
        }
        let descriptor = handle.fileDescriptor
        let failure = await ExternalWait.wait(on: "harness.template-lock") { (resumer: TrackedResumer<Int32, Never>) in
            let thread = Thread { _ = resumer.resume(returning: lockExclusively(descriptor)) }
            thread.name = "app.fabric.harness.template-lock"
            thread.start()
        }
        guard failure == 0 else {
            try? handle.close()
            throw .fileSystem(operation: "lock the template lock", path: file.path(), reason: "errno \(failure)")
        }
        return RunFolderLock(handle: handle)
    }

    /// Releases the lock and closes the file.
    func release() {
        _ = flock(handle.fileDescriptor, LOCK_UN)
        try? handle.close()
    }

    /// Takes the exclusive lock on `descriptor`, retrying a call a signal interrupted; answers `0` or the `errno`.
    private static func lockExclusively(_ descriptor: Int32) -> Int32 {
        while flock(descriptor, LOCK_EX) != 0 {
            let failure = errno
            guard failure == EINTR else {
                return failure
            }
        }
        return 0
    }
}
