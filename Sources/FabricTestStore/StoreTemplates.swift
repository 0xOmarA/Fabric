package import FabricCore
package import FabricStore
package import FabricTestScratch
package import Foundation
internal import Synchronization

/// Account stores for tests, cloned from a template instead of created (docs/TESTING.md 2, CR-W13-28).
///
/// Creating an account store runs every module's DDL, a `VACUUM` and two power-safe commits; a unit run creates about a
/// thousand. Here the first request for a module set and build in a process creates one template with the real
/// `AccountStoreFile.create`, under the process's scratch folder, and every request clones it (`AccountStoreFile.adopt`):
/// a copy-on-write clone of the closed file plus one transaction that writes the new store's identity and creator. The
/// result is the store `create` makes (`StoreTemplateEquivalenceTests`). Creation tests keep calling `create`.
///
/// Both steps block on SQLite and the file system, so they run on threads of their own, never on the cooperative pool
/// or the main actor; the caller waits at an external wait, so a test clock's `settle()` does not wait for them.
///
/// ```swift
/// let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "root")), account: account)
/// let storeID = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
/// ```
package enum StoreTemplates {
    /// Creates the store of `store` with a new random identity, as `AccountStoreFile.create` does, and returns it.
    package static func createAccountStore(
        _ store: StoreLocation, modules: SchemaModuleSet, creator: ProcessRole,
        build: BuildNumber = BuildIdentity.buildNumber
    ) async throws(StoreTemplateFailure) -> StoreID {
        let storeID = StoreID.random()
        try await createAccountStore(store, identity: storeID, modules: modules, creator: creator, build: build)
        return storeID
    }

    /// Creates the store of `store` with the identity `storeID` chosen before it exists, as login does (EI 1.6, 1.9).
    package static func createAccountStore(
        _ store: StoreLocation, identity storeID: StoreID, modules: SchemaModuleSet, creator: ProcessRole,
        build: BuildNumber = BuildIdentity.buildNumber
    ) async throws(StoreTemplateFailure) {
        let template = try await self.template(modules: modules, build: build)
        let adopted = await BlockingThread.run("store.template.adopt") { () -> Result<Void, StoreFailure> in
            Result { () throws(StoreFailure) in
                try AccountStoreFile.adopt(template: template, as: store, identity: storeID, creator: creator, build: build)
            }
        }
        do {
            try adopted.get()
        } catch {
            throw .store(error)
        }
    }
}

/// The templates themselves, for the tests of the facility.
extension StoreTemplates {
    /// The closed template file the stores of `modules` and `build` are cloned from, built on first request; every
    /// request for the same module types in the same order and the same build gets the same file.
    package static func template(modules: SchemaModuleSet, build: BuildNumber) async throws(StoreTemplateFailure) -> URL {
        try await TemplateShelf.shared.template(for: TemplateKey(modules: modules, build: build))
    }
}

/// Why a templated store could not be made.
package enum StoreTemplateFailure: Error, Sendable {
    /// The process's scratch folder, which holds the templates, could not be claimed.
    case scratch(ScratchFailure)
    /// Creating the template or adopting it as the requested store failed.
    case store(StoreFailure)
}

/// What one template is built for: the same module types in the same order make the same file, and the build is part of
/// the creation's ownership row.
struct TemplateKey: Hashable, Sendable {
    /// The account-store modules.
    let modules: SchemaModuleSet
    /// The build the template is created by.
    let build: BuildNumber
}

/// The process's templates: one per key, built once by the first request on a thread of its own while later requests
/// for the same key wait for it.
final class TemplateShelf: Sendable {
    /// The one shelf of the process; templates live as long as the process's scratch folder.
    static let shared = TemplateShelf()

    /// Templates by key, and the requests waiting for one under construction.
    private let state = Mutex(ShelfState())

    /// The closed template file of `key`, building it on first request. A failed build is reported to every request
    /// that waited for it and forgotten, so a later request tries again.
    func template(for key: TemplateKey) async throws(StoreTemplateFailure) -> URL {
        let result = await ExternalWait.wait(on: "store.template.build") {
            (resumer: TrackedResumer<Result<URL, StoreTemplateFailure>, Never>) in
            let step = state.withLock { shelf -> ShelfStep in
                switch shelf.entries[key] {
                case .ready(let url):
                    return .answer(url)
                case .building(let waiting):
                    shelf.entries[key] = .building(waiting + [resumer])
                    return .wait
                case nil:
                    shelf.entries[key] = .building([resumer])
                    shelf.built += 1
                    return .build(index: shelf.built)
                }
            }
            switch step {
            case .answer(let url):
                _ = resumer.resume(returning: .success(url))
            case .wait:
                break
            case .build(let index):
                BlockingThread.start("store.template.build") { [self] in finish(key, Self.build(key, index: index)) }
            }
        }
        return try result.get()
    }

    /// Records the outcome of `key`'s build and answers every request that waited for it.
    private func finish(_ key: TemplateKey, _ outcome: Result<URL, StoreTemplateFailure>) {
        let waiting = state.withLock { shelf -> [TrackedResumer<Result<URL, StoreTemplateFailure>, Never>] in
            guard case .building(let waiting) = shelf.entries[key] else {
                return []
            }
            switch outcome {
            case .success(let url): shelf.entries[key] = .ready(url)
            case .failure: shelf.entries[key] = nil
            }
            return waiting
        }
        waiting.forEach { _ = $0.resume(returning: outcome) }
    }

    /// Creates the template of `key` with the real creation path in `store-templates/<index>/` of the process's
    /// scratch folder and returns its closed store file. Blocks the calling thread.
    private static func build(_ key: TemplateKey, index: Int) -> Result<URL, StoreTemplateFailure> {
        let folder: URL
        do {
            folder = try TestScratch.processFolder()
                .appending(path: "store-templates", directoryHint: .isDirectory)
                .appending(path: "\(index)", directoryHint: .isDirectory)
        } catch {
            return .failure(.scratch(error))
        }
        do {
            let location = StoreLocation(root: FabricPaths(root: folder), account: try templateAccount())
            try AccountStoreFile.create(
                location, identity: StoreID.random(), modules: key.modules, creator: .host, build: key.build)
            return .success(location.paths.store)
        } catch {
            return .failure(.store(error))
        }
    }

    /// The account a template is created under; the clone takes the requested account's paths instead.
    private static func templateAccount() throws(StoreFailure) -> AccountKey {
        do {
            return try AccountKey("00000000000000000000000000000000")
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the template account key is malformed"))
        }
    }
}

/// The shelf's mutable state.
private struct ShelfState: Sendable {
    /// Each key's template or its construction.
    var entries: [TemplateKey: ShelfEntry] = [:]
    /// Templates started so far, which numbers their folders.
    var built = 0
}

/// One key's template.
private enum ShelfEntry: Sendable {
    /// Under construction, with the requests that wait for it.
    case building([TrackedResumer<Result<URL, StoreTemplateFailure>, Never>])
    /// Built: the closed store file.
    case ready(URL)
}

/// What a request does after reading the shelf.
private enum ShelfStep {
    /// The template exists: answer at once.
    case answer(URL)
    /// Another request is building it: wait for that build.
    case wait
    /// Nobody has asked before: build it as template number `index`.
    case build(index: Int)
}
