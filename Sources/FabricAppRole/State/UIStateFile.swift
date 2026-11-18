package import FabricCore
package import FabricStore
internal import FabricUI
internal import os

/// `ui.sqlite` as the app's composition root opens it (ES 1.8.14, backbone 3.1): once, with every module of the file
/// (the composer's drafts, the window's selection and the themes brought in, DESIGN.md 2.7.6), single writer the app
/// holding `app.lock`, crash-safe with `CorruptionPolicy.recreate`, so a damaged file is renamed aside (Settings ›
/// Storage can still recover its drafts) and the UI starts with defaults.
///
/// Drafts are user text, each sealed with its own account's sealing key (`DraftStore` with `DraftSealingKeys`, rows
/// with their own keys: `DatabaseSealing.perRowKeys`); the selection is not.
///
/// ```swift
/// let state = try await UIStateFile.open(paths)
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
            try SchemaModuleSet([DraftModule.self, SelectionModule.self, ThemeModule.self])
        }
    }

    /// Opens (creating if missing, recreating if damaged) `ui.sqlite` under `paths`.
    package static func open(_ paths: FabricPaths) async throws(StoreFailure) -> UIStateFile {
        let modules: SchemaModuleSet
        do {
            modules = try Self.modules
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "ui state module set: \(error)"))
        }
        switch try await SharedDatabase.open(paths.uiStore, kind: .uiState, modules: modules, profile: .app, sealing: .perRowKeys) {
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

    /// Forgets the selection when it is a room of an account not in `accounts` (the accounts signed in or signing in on
    /// this Mac), so the room ID of an account that left does not stay in `ui.sqlite`; whether it went.
    @discardableResult
    package func keepOnly(_ accounts: Set<AccountKey>) async throws(StoreFailure) -> Bool {
        let kept = Set(accounts.map { Array($0.rawValue.utf8) })
        return try await database.write { txn throws(StoreFailure) in
            guard let row = try txn.query(SelectionQuery.current, NoBindings()).first, !kept.contains(row.account) else {
                return false
            }
            try txn.execute(SelectionStatement.clear, SelectionBindings.none)
            return true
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
