package import FabricAPI
package import FabricCore
package import FabricStore

/// The registry's `pending_server_logout` rows (EI 1.5, 1.11): the server logouts still owed after a local
/// wipe, with the attempts and last failure class that the health view shows.
///
/// The registry is multi-writer and unfenced, so the app and the agent both write these rows; every write is a
/// single statement or a single transaction guarded by the account row's `stage_seq`. The row is written in
/// `savingServerLogout` together with the pending-logout Keychain item and removed only by `complete`, which
/// deletes it and the account row in one transaction once the server logout is done. A row therefore exists
/// exactly while a server logout is owed: an account at `loggingOut(.serverLogout)` without one is an account for
/// which none was possible (the credentials were unreadable, or the store was retired).
///
/// ```swift
/// let database = try await SharedDatabase.open(paths.registry, kind: .registry, modules: try .registry, profile: .app)
/// let logouts = PendingServerLogouts(database: database.database)
/// try await logouts.save(account, homeserver: record.homeserver, api: record.authAPI)
/// ```
package actor PendingServerLogouts {
    /// `registry.sqlite`.
    private let database: SharedDatabase

    /// The rows of an open registry database.
    package init(database: SharedDatabase) {
        self.database = database
    }

    /// Opens (creating if missing) `registry.sqlite` under `paths` with the registry's modules; its connections count in
    /// `census` (`SharedDatabase.open`: standalone in every composition, CR-W13-112).
    package static func open(_ paths: FabricPaths, profile: ConnectionProfile, census: ResourceCensus = .standalone()) async throws(RegistryFailure)
        -> PendingServerLogouts
    {
        let modules: SchemaModuleSet
        do {
            modules = try SchemaModuleSet.registry
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "registry module set: \(error)")))
        }
        do throws(StoreFailure) {
            let opening = try await SharedDatabase.open(paths.registry, kind: .registry, modules: modules, profile: profile, census: census)
            return PendingServerLogouts(database: opening.database)
        } catch {
            throw .store(error)
        }
    }

    /// Closes this instance's connections to `registry.sqlite` (`SharedDatabase.close()`), as the end of the process
    /// that opened them does: a crash world's end action, so a simulated process gives its descriptors back (CR-W13-112).
    /// No composition root calls it. Every later read or write throws; closing again does nothing more.
    package func close() async {
        await database.close()
    }

    /// The account's row.
    package func lookup(_ account: AccountKey) async throws(StoreFailure) -> PendingServerLogoutLookup {
        try await database.read { txn throws(StoreFailure) in
            try txn.query(PendingLogoutQuery.byKey, account.rawValue).first.map { .owed($0.logout) } ?? .noneOwed
        }
    }

    /// The users of `rows` (the registry's accounts, in its order) whose session this Mac signed out of but the server
    /// still lists: an owed server logout that has failed at least once, so the journal keeps trying. Settings says so
    /// for each (H-4): only another device's Sessions or the next successful attempt removes the session.
    package func unendedSessions(among rows: [RegisteredAccount]) async throws(StoreFailure) -> [UserId] {
        var users: [UserId] = []
        for row in rows {
            guard case .loggingOut(.serverLogout) = row.stage, case .owed(let owed) = try await lookup(row.key), owed.attempts > 0 else {
                continue
            }
            users.append(row.userId)
        }
        return users
    }

    /// Records that `account` owes a server logout at `homeserver` through `api`, with no attempt made yet; a
    /// repeat of the step after a kill rewrites the same row.
    package func save(_ account: AccountKey, homeserver: HomeserverURL, api: AuthAPI) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(PendingLogoutWrite.upsert, Parameters(account.rawValue, homeserver.baseText, api.rawValue))
        }
    }

    /// Removes the account's row: the step that writes it found that no server logout is possible after all.
    package func discard(_ account: AccountKey) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(PendingLogoutDelete.byKey, account.rawValue)
        }
    }

    /// Counts one failed attempt with its failure class and returns the attempt number it was; a row another
    /// process removed meanwhile (it completed the journal) is a constraint failure, and the next pass finds the
    /// journal finished.
    package func recordFailure(_ account: AccountKey, _ failure: FailureClass) async throws(StoreFailure) -> RetryAttempt {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(PendingLogoutAttempt.failed, Parameters(failure.name.rawValue, account.rawValue))
            guard let row = try txn.query(PendingLogoutQuery.byKey, account.rawValue).first else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "pending server logout row gone while it was attempted"))
            }
            do {
                return try RetryAttempt(Int(clamping: row.logout.attempts))
            } catch {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "pending logout attempts: \(error)"))
            }
        }
    }

    /// Ends the journal of `account`: deletes its pending row, its account row, its owed guest leaves and its stored
    /// lock in one transaction, if the account row still holds `loggingOut(.serverLogout)` at `expected`.
    package func complete(_ account: AccountKey, expected: StageSequence) async throws(StoreFailure) -> JournalCompletion {
        try await database.write { txn throws(StoreFailure) in
            guard let current = try txn.query(RegistryRowQuery.byKey, account.rawValue).first?.account else {
                return .alreadyGone
            }
            guard current.sequence == expected, case .loggingOut(.serverLogout) = current.stage else {
                return .lostRace(current: current)
            }
            try txn.execute(PendingLogoutDelete.byKey, account.rawValue)
            try txn.execute(RegistryRemoveStatement.remove, Parameters(account.rawValue, expected.value))
            try txn.execute(PendingGuestLeaveClear.all, account.rawValue)
            try txn.execute(AccountLockClear.one, account.rawValue)
            return .removed
        }
    }
}

/// Whether an account owes a server logout.
package enum PendingServerLogoutLookup: Sendable, Equatable {
    /// A server logout is owed.
    case owed(PendingServerLogout)
    /// No row: none is owed, or none was possible.
    case noneOwed
}

/// One `pending_server_logout` row.
package struct PendingServerLogout: Sendable, Equatable {
    /// The homeserver the logout goes to.
    package let homeserver: HomeserverURL
    /// The API that issued the tokens.
    package let api: AuthAPI
    /// Failed attempts so far.
    package let attempts: Int64
    /// The class of the last failure, once an attempt failed.
    package let lastFailure: LastLogoutFailure
}

/// The last failure of a server logout, as the health view shows it.
package enum LastLogoutFailure: Sendable, Equatable {
    /// No attempt has failed yet.
    case none
    /// The last attempt failed with this class.
    case failed(FailureClassName)
}

/// How the end of a journal went.
package enum JournalCompletion: Sendable, Equatable {
    /// Both rows are gone.
    case removed
    /// The account row was already gone (another process completed the journal).
    case alreadyGone
    /// The account row changed first; nothing was deleted.
    case lostRace(current: RegisteredAccount)
}

/// One decoded row.
struct PendingLogoutRow: SQLRowDecodable, Sendable {
    /// The row.
    let logout: PendingServerLogout

    /// Decodes `homeserver, auth_api, attempts, last_failure`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawHomeserver = try row.text(0)
        let api = try row.code(AuthAPI.self, 1)
        let attempts = try row.int64(2)
        let failure = try row.optionalText(3)
        guard let homeserver = try? HomeserverURL(validating: rawHomeserver) else {
            throw row.failure(0, .outOfRange)
        }
        let lastFailure: LastLogoutFailure
        switch failure.map(FailureClassName.init(rawValue:)) {
        case .none: lastFailure = .none
        case .some(.some(let name)): lastFailure = .failed(name)
        case .some(.none): throw row.failure(3, .outOfRange)
        }
        logout = PendingServerLogout(homeserver: homeserver, api: api, attempts: attempts, lastFailure: lastFailure)
    }
}

/// Reads one row.
enum PendingLogoutQuery: StoreQuery {
    /// The row of one account.
    case byKey

    /// The account key.
    typealias Bindings = String
    /// The decoded row.
    typealias Row = PendingLogoutRow

    /// The SQL.
    var sql: StaticString {
        "SELECT homeserver, auth_api, attempts, last_failure FROM pending_server_logout WHERE account_key = ?"
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Writes one row with no attempt made.
enum PendingLogoutWrite: StoreStatement {
    /// Insert or replace.
    case upsert

    /// Key, homeserver, API code.
    typealias Bindings = Parameters<String, String, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO pending_server_logout (account_key, homeserver, auth_api, attempts, last_failure)
        VALUES (?, ?, ?, 0, NULL)
        """
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Counts a failed attempt.
enum PendingLogoutAttempt: StoreStatement {
    /// `attempts + 1` and the failure class.
    case failed

    /// Failure class name, key.
    typealias Bindings = Parameters<String, String>

    /// The SQL.
    var sql: StaticString {
        "UPDATE pending_server_logout SET attempts = attempts + 1, last_failure = ? WHERE account_key = ?"
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Deletes one row.
enum PendingLogoutDelete: StoreStatement {
    /// The row of one account.
    case byKey

    /// The account key.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM pending_server_logout WHERE account_key = ?" }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}
