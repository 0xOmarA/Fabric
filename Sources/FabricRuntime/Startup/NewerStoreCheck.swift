package import FabricCore
package import FabricStore
internal import Foundation
internal import os

/// The check an app of an older build makes before it opens, registers or writes anything: whether a newer copy of
/// Fabric has already moved this Mac's data past what this build understands.
///
/// The person keeps older copies (on the Desktop) beside the newest one. An older copy that went on after the newest one
/// had changed an account store would put its own background part in the newest one's place, and that part can never own
/// the account (`schemaTooNew`), so nothing would notify while Fabric is closed until the newest copy was opened again.
/// So when any file is one this build may not write (an account store with a module newer than this build or unknown to
/// it, or any file whose floors exclude this build), the app changes nothing: it registers and replaces no background
/// part, opens no store as a writer, writes no file, says so in the window and quits when the person chooses Quit
/// (`AppComposition`). The background part that is registered stays the newest one that ran.
///
/// Every file is read on a connection that cannot write it (`StoreFileAccess`); account folders are those of
/// `accounts/` whose names are account keys (a wiped account's tombstone, `.wipe-<key>`, is not one). A file that cannot be
/// read is logged and left to the normal open, which reports it: the check only ever stops a launch on a file it read.
///
/// ```swift
/// if case .newer(let file, let version) = await NewerStoreCheck.survey(system.paths, profile: .app) {
///     window.showNewerVersionPage(quit: quit)
/// }
/// ```
package enum NewerStoreCheck {
    /// The first file under `paths` this build may not write, or `noneNewer`.
    package static func survey(
        _ paths: FabricPaths, profile: ConnectionProfile, build: BuildNumber = BuildIdentity.buildNumber, keeping catalogs: LaunchCatalogs? = nil
    ) async -> NewerStoreFinding {
        let accountModules: SchemaModuleSet
        do {
            accountModules = try AccountComposition.accountModules()
        } catch {
            Log.launch.fault("the account store's modules are inconsistent: \(cases: error)")
            return .noneNewer
        }
        var files: [(NewerStoreFile, URL, StoreFileKind, SchemaModuleSet)] = [
            (.registry, paths.registry, .registry, .empty), (.agentStatus, paths.agentStore, .agentStatus, .empty), (.uiState, paths.uiStore, .uiState, .empty),
        ]
        for account in accounts(under: paths) {
            let folder = paths.account(account)
            files.append((.accountStore(account), folder.store, .accountStore, accountModules))
            files.append((.inbox(account), folder.inbox, .inbox, .empty))
        }
        for (file, url, kind, modules) in files {
            let reading: FileAccessReading
            do {
                reading = try await StoreFileAccess.read(url, kind: kind, modules: modules, profile: profile, build: build, keeping: catalogs)
            } catch {
                Log.launch.error("a file could not be checked for a newer version: \(cases: file), \(cases: error)")
                continue
            }
            switch reading {
            case .absent, .present(.writable): continue
            case .present(.readOnly(let version)), .present(.unreadable(let version)): return .newer(file, version)
            }
        }
        return .noneNewer
    }

    /// The accounts whose folders are under `accounts/`, in name order; none when the folder is missing or unreadable.
    private static func accounts(under paths: FabricPaths) -> [AccountKey] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: paths.accounts.path(percentEncoded: false))
        } catch {
            return []
        }
        return names.sorted().compactMap { name in try? AccountKey(name) }
    }
}

/// What `NewerStoreCheck` found.
package enum NewerStoreFinding: Sendable, Equatable {
    /// This build may write every file there is.
    case noneNewer
    /// This file holds a module at this version, which this build may not write.
    case newer(NewerStoreFile, SchemaVersion)
}

/// A file `NewerStoreCheck` reads.
package enum NewerStoreFile: Sendable, Equatable {
    /// An account's store.
    case accountStore(AccountKey)
    /// An account's command inbox.
    case inbox(AccountKey)
    /// `registry.sqlite`.
    case registry
    /// `agent.sqlite`.
    case agentStatus
    /// `ui.sqlite`.
    case uiState
}
