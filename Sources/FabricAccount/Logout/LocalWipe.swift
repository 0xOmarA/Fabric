package import FabricCore
package import Foundation

/// The file deletions of the logout journal's `wipingLocal` step (EI 1.11): the account directory
/// `accounts/<AccountKey>/` (store, inbox, staging) and the cache directory `<caches>/<AccountKey>/`.
///
/// The account directory first leaves its place in one atomic rename, under the wipe lease, to
/// `accounts/.wipe-<AccountKey>`; the recursive deletion of that tombstone follows, and the cache directory leaves its
/// place the same way (to `<caches>/.wipe-<AccountKey>`) before its own deletion.
/// A kill during the recursive deletion therefore never leaves a half-deleted store at the account's own path:
/// the next run finds either the whole directory (and renames it under a new lease) or none (and finishes the
/// tombstone's deletion, which needs no lease because no process can open a store that is not at its path).
/// Every call tolerates "already gone", so a repeat after a kill does only what is left. Every call needs the
/// consent the journal rebuilt from its persisted stage (backbone 5.4).
///
/// ```swift
/// let wipe = LocalWipe(paths: paths)
/// if wipe.directoryPresent(of: account) { try wipe.retireDirectory(of: account, consent: consent) }
/// try wipe.removeRemains(of: account, consent: consent)
/// ```
package struct LocalWipe: Sendable {
    /// The data and cache roots.
    private let paths: FabricPaths

    /// The wipe of accounts under `paths`.
    package init(paths: FabricPaths) {
        self.paths = paths
    }

    /// Whether the account directory is still at its path.
    package func directoryPresent(of account: AccountKey) -> Bool {
        Self.exists(paths.account(account).directory)
    }

    /// Moves the account directory to its tombstone in one rename, replacing a tombstone a killed earlier run
    /// left behind; does nothing when the directory is already gone.
    package func retireDirectory(of account: AccountKey, consent: DestructiveConsent) throws(LocalWipeFailure) {
        guard consent.subject == .account(account) else {
            throw .consentForAnotherSubject
        }
        let directory = paths.account(account).directory
        guard Self.exists(directory) else {
            return
        }
        let tombstone = tombstone(of: account)
        try Self.remove(tombstone)
        do {
            try FileManager.default.moveItem(at: directory, to: tombstone)
        } catch {
            throw .fileSystem(Self.code(of: error))
        }
    }

    /// Deletes the tombstone and the account's cache directory, whichever still exist. The cache directory first leaves its
    /// place in one rename to `<caches>/.wipe-<AccountKey>`: the media cache makes its folders inside that directory one
    /// level at a time and never the directory itself (backbone 3.1), so once the rename happened no cache write of a
    /// process still showing the account can make the directory again, and the recursive deletion that follows is final.
    /// A kill between the two leaves the cache tombstone, which the repeat deletes.
    package func removeRemains(of account: AccountKey, consent: DestructiveConsent) throws(LocalWipeFailure) {
        guard consent.subject == .account(account) else {
            throw .consentForAnotherSubject
        }
        try Self.remove(tombstone(of: account))
        let cacheTombstone = paths.cacheTombstone(of: account)
        let cacheDirectory = paths.account(account).cacheDirectory
        if Self.exists(cacheDirectory) {
            try Self.remove(cacheTombstone)
            do {
                try FileManager.default.moveItem(at: cacheDirectory, to: cacheTombstone)
            } catch {
                let code = Self.code(of: error)
                guard code == NSFileNoSuchFileError else {
                    throw .fileSystem(code)
                }
            }
        }
        try Self.remove(cacheTombstone)
    }

    /// `accounts/.wipe-<AccountKey>`.
    package func tombstone(of account: AccountKey) -> URL {
        paths.accounts.appending(path: ".wipe-" + account.rawValue, directoryHint: .isDirectory)
    }

    /// Removes `url` recursively unless it is already gone.
    private static func remove(_ url: URL) throws(LocalWipeFailure) {
        guard exists(url) else {
            return
        }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            let code = code(of: error)
            guard code != NSFileNoSuchFileError else {
                return
            }
            throw .fileSystem(code)
        }
    }

    /// Whether anything exists at `url`.
    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// The Cocoa error code of a file-manager failure.
    private static func code(of error: any Error) -> Int {
        (error as NSError).code
    }
}

/// Why a deletion of the wipe did not complete; the step stays `wipingLocal` and repeats.
package enum LocalWipeFailure: Error, Sendable, Equatable {
    /// The file manager failed with this Cocoa error code.
    case fileSystem(Int)
    /// The consent names something other than this account.
    case consentForAnotherSubject
}
