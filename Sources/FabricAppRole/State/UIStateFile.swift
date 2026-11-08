package import FabricCore
package import FabricStore
internal import FabricUI
internal import Synchronization
internal import os

/// `ui.sqlite` as the app's composition root opens it (ES 1.8.14, backbone 3.1): once, with every module of the file
/// (the composer's drafts and the window's selection), single writer the app holding `app.lock`, crash-safe with
/// `CorruptionPolicy.recreate`, so a damaged file is renamed aside (Settings › Storage can still recover its drafts)
/// and the UI starts with defaults.
///
/// Drafts are user text, sealed with the shown account's sealing key (`ShownAccountSealing`); the selection is not.
///
/// ```swift
/// let state = try await UIStateFile.open(paths, sealing: sealing)
/// let selection = try await SelectionStore(database: state.database).selection()
/// ```
nonisolated package struct UIStateFile: Sendable {
    /// The open database.
    package let database: SharedDatabase
    /// Whether opening recreated a damaged file.
    package let opening: UIStateOpening

    /// The modules of the file.
    package static var modules: SchemaModuleSet {
        get throws(SchemaModuleSetError) {
            try SchemaModuleSet([DraftModule.self, SelectionModule.self])
        }
    }

    /// Opens (creating if missing, recreating if damaged) `ui.sqlite` under `paths`.
    package static func open(_ paths: FabricPaths, sealing: ShownAccountSealing) async throws(StoreFailure) -> UIStateFile {
        let modules: SchemaModuleSet
        do {
            modules = try Self.modules
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "ui state module set: \(error)"))
        }
        switch try await SharedDatabase.open(paths.uiStore, kind: .uiState, modules: modules, profile: .app, sealing: .provider(sealing)) {
        case .opened(let database):
            return UIStateFile(database: database, opening: .opened)
        case .recreated(let database, _):
            Log.ui.fault("ui.sqlite was damaged; renamed aside and recreated")
            return UIStateFile(database: database, opening: .recreated)
        }
    }
}

/// Whether opening `ui.sqlite` recreated it.
nonisolated package enum UIStateOpening: Sendable, Equatable {
    /// Opened as it was.
    case opened
    /// Damaged: renamed aside and created empty.
    case recreated
}

/// The window's last selection in `ui.sqlite`, off the main actor.
package actor SelectionStore {
    /// The open `ui.sqlite`.
    private let database: SharedDatabase

    /// A store over the open file.
    package init(database: SharedDatabase) {
        self.database = database
    }

    /// The stored selection.
    package func selection() async throws(StoreFailure) -> StoredSelection {
        let row = try await database.read { txn throws(StoreFailure) in
            try txn.query(SelectionQuery.current, NoBindings()).first
        }
        guard let row, let account = try? AccountKey(String(decoding: row.account, as: UTF8.self)), let room = try? RoomId(row.room) else {
            return .none
        }
        return .room(account, room)
    }

    /// Records `room` of `account` as the selection.
    package func select(_ room: RoomId, of account: AccountKey) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(SelectionStatement.set, SelectionBindings.row(account: Array(account.rawValue.utf8), room: room.rawValue))
        }
    }

    /// Forgets the selection.
    package func clear() async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(SelectionStatement.clear, SelectionBindings.none)
        }
    }
}

/// The window's last selection.
nonisolated package enum StoredSelection: Sendable, Equatable {
    /// No room was selected (or the row did not decode).
    case none
    /// This room of this account.
    case room(AccountKey, RoomId)
}

/// The sealing key `ui.sqlite` seals drafts with: the shown account's, which the window switches when it shows another
/// account (never when an account is only opened, or refused). Without a shown account (no account signed in yet) a
/// seal is refused as `interactionRequired`, so a draft is never written unsealed.
nonisolated package final class ShownAccountSealing: SealingKeyProvider {
    /// The shown account and its provider, if any.
    private let current = Mutex<ShownSealing?>(nil)

    /// A provider with no account shown.
    package init() {}

    /// Seals with `provider`, the key of `account`, from now on.
    package func show(_ provider: any SealingKeyProvider, of account: AccountKey) {
        current.withLock { $0 = ShownSealing(account: account, provider: provider) }
    }

    /// The account whose key seals drafts now, if any.
    package var shownAccount: AccountKey? {
        current.withLock { $0?.account }
    }

    /// The shown account's key, or unavailable.
    package func currentSealingKey() -> SealingKeyRead {
        guard let shown = current.withLock({ $0 }) else {
            return .unavailable(.interactionRequired)
        }
        return shown.provider.currentSealingKey()
    }
}

/// The account whose key seals drafts, with its provider.
nonisolated private struct ShownSealing: Sendable {
    /// The account.
    let account: AccountKey
    /// Its sealing key.
    let provider: any SealingKeyProvider
}
