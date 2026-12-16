package import Foundation

/// Every file location of one Fabric root (backbone 3.1, 2.1).
///
/// One type names the files so that the app, the agent, the host and tests agree on them; tests pass a
/// temporary root, production uses `standard(for:)`. Creating directories, marking `accounts/` excluded
/// from backup and opening files is the store layer's work; this type only computes URLs, and the folders
/// inside an account directory are `AccountFolder`s, which never create the account directory.
///
/// ```swift
/// let paths = try FabricPaths.standard(for: BuildIdentity.channel)
/// let store = paths.account(key).store
/// ```
package struct FabricPaths: Sendable, Equatable {
    /// The data root (`~/Library/Application Support/Fabric`, `Fabric Dev` or `Fabric Tests`).
    package let root: URL
    /// The cache root (`~/Library/Caches/Fabric`, `Fabric Dev` or `Fabric Tests`): re-downloadable media only.
    package let cachesRoot: URL

    /// Paths under a data root, with the cache root inside it (tests).
    package init(root: URL) {
        self.init(root: root, cachesRoot: root.appending(path: "Caches", directoryHint: .isDirectory))
    }

    /// Paths under an explicit data root and cache root.
    package init(root: URL, cachesRoot: URL) {
        self.root = root
        self.cachesRoot = cachesRoot
    }

    /// The production paths of a channel in the user's Library.
    package static func standard(for channel: Channel) throws(FabricPathsError) -> FabricPaths {
        let manager = FileManager.default
        guard let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw .applicationSupportUnavailable
        }
        guard let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            throw .cachesUnavailable
        }
        return FabricPaths(
            root: support.appending(path: channel.dataRootName, directoryHint: .isDirectory),
            cachesRoot: caches.appending(path: channel.dataRootName, directoryHint: .isDirectory))
    }

    /// `accounts/`, excluded from backup.
    package var accounts: URL { root.appending(path: "accounts", directoryHint: .isDirectory) }
    /// `app.lock`, held by the running app.
    package var appLock: URL { root.appending(path: "app.lock", directoryHint: .notDirectory) }
    /// `agent.lock`, held by the agent singleton.
    package var agentLock: URL { root.appending(path: "agent.lock", directoryHint: .notDirectory) }
    /// `agent.sqlite`, the agent's crash-safe status store.
    package var agentStore: URL { root.appending(path: "agent.sqlite", directoryHint: .notDirectory) }
    /// `registry.sqlite`, the account registry.
    package var registry: URL { root.appending(path: "registry.sqlite", directoryHint: .notDirectory) }
    /// `ui.sqlite`, the app's crash-safe UI state.
    package var uiStore: URL { root.appending(path: "ui.sqlite", directoryHint: .notDirectory) }
    /// The device ID each server's next sign-in asks for (`FileSignInDevices`).
    package var signInDevices: URL { root.appending(path: "sign-in-devices.json", directoryHint: .notDirectory) }

    /// The paths of one account.
    package func account(_ key: AccountKey) -> AccountPaths {
        AccountPaths(
            directory: accounts.appending(path: key.rawValue, directoryHint: .isDirectory),
            cacheDirectory: cachesRoot.appending(path: key.rawValue, directoryHint: .isDirectory))
    }

    /// `<cachesRoot>/.wipe-<AccountKey>`, where the logout wipe moves an account's cache directory before deleting it
    /// (EI 1.11), so nothing can make a folder inside the directory once the wipe moved it.
    package func cacheTombstone(of key: AccountKey) -> URL {
        cachesRoot.appending(path: ".wipe-" + key.rawValue, directoryHint: .isDirectory)
    }
}

/// The files of one account (backbone 3.1).
package struct AccountPaths: Sendable, Equatable {
    /// `accounts/<AccountKey>/`.
    package let directory: URL
    /// `<cachesRoot>/<AccountKey>/`, the account's cache directory. Only the owner makes it, at every acquisition under its
    /// lease (backbone 3.1), and only the logout wipe removes it; everything inside it is made one level at a time
    /// (``mediaFolder``), so a cache write after the wipe never brings the directory back.
    package let cacheDirectory: URL

    /// `<cachesRoot>/<AccountKey>/media/`, the content-addressed media cache.
    package var mediaCache: URL { mediaFolder.url }
    /// `media/` as the media cache creates it: inside the account's cache directory, never with it (backbone 3.1).
    package var mediaFolder: AccountFolder { AccountFolder(["media"], in: cacheDirectory) }

    /// `store.sqlite`, the fenced account store.
    package var store: URL { directory.appending(path: "store.sqlite", directoryHint: .notDirectory) }
    /// `store.sqlite.creating`, a new store before it is renamed into place (backbone 3.8).
    package var creatingStore: URL { directory.appending(path: "store.sqlite.creating", directoryHint: .notDirectory) }
    /// `search.sqlite`, the sealed search file (DC 2.8), attached to the store's search connections as `search`.
    package var searchFile: URL { directory.appending(path: "search.sqlite", directoryHint: .notDirectory) }
    /// `search.sqlite.next`, the search file a key change is building (DC 2.8.9).
    package var nextSearchFile: URL { directory.appending(path: "search.sqlite.next", directoryHint: .notDirectory) }
    /// `owner.lock`, the ownership lock.
    package var ownerLock: URL { directory.appending(path: "owner.lock", directoryHint: .notDirectory) }
    /// `inbox.sqlite`, the multi-writer command inbox.
    package var inbox: URL { directory.appending(path: "inbox.sqlite", directoryHint: .notDirectory) }
    /// `staging/`, write-once files of command producers.
    package var staging: URL { stagingFolder.url }
    /// `staging/spill/`, large response bodies; emptied at every acquisition (backbone 2.1).
    package var spill: URL { spillFolder.url }
    /// `staging/` as its writers create it: never with the account directory (backbone 3.1).
    package var stagingFolder: AccountFolder { AccountFolder(["staging"], in: directory) }
    /// `staging/spill/` as its writers create it: never with the account directory (backbone 3.1).
    package var spillFolder: AccountFolder { stagingFolder.appending("spill") }

    /// The complete spill file of one reader.
    package func spillFile(_ name: SpillFileName) -> URL {
        spill.appending(path: name.fileName, directoryHint: .notDirectory)
    }

    /// The file a spill is written to before it is renamed complete (`<name>.partial`).
    package func partialSpillFile(_ name: SpillFileName) -> URL {
        spill.appending(path: name.partialFileName, directoryHint: .notDirectory)
    }
}

/// The fixed spill file names, one per concurrent reader (backbone 2.1).
package enum SpillFileName: Sendable, Hashable {
    /// `sync.json`: the acknowledging stream.
    case sync
    /// `bootstrap.json`: the app's bootstrap job.
    case bootstrap
    /// `intent-<intent id>.json`: the steps of one intent, by the intent ID's bytes.
    case intent(idBytes: [UInt8])

    /// The file name.
    package var fileName: String {
        switch self {
        case .sync: "sync.json"
        case .bootstrap: "bootstrap.json"
        case .intent(let idBytes): "intent-\(Hexadecimal.encode(idBytes)).json"
        }
    }

    /// The name of the file written before it is renamed complete (`<name>.partial`).
    package var partialFileName: String { fileName + ".partial" }
}

/// Why the standard paths could not be computed.
package enum FabricPathsError: Error, Sendable, Equatable {
    /// The user's Application Support directory is unknown.
    case applicationSupportUnavailable
    /// The user's Caches directory is unknown.
    case cachesUnavailable
}
