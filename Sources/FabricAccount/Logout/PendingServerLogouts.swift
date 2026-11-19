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

    /// What Settings says about server sign-outs (EI 1.11, H-4): for each account of `rows` (the registry's accounts, in
    /// its order) whose owed server logout has failed at least once, that Fabric keeps trying; then every notice of a
    /// sign-out that stopped trying, could not try, or cannot be ended from this Mac, until the person dismisses it.
    package func signOutNotices(among rows: [RegisteredAccount]) async throws(StoreFailure) -> [SignOutNotice] {
        var notices: [SignOutNotice] = []
        for row in rows {
            guard case .loggingOut(.serverLogout) = row.stage, case .owed(let owed) = try await lookup(row.key), owed.attempts > 0 else {
                continue
            }
            notices.append(SignOutNotice(account: row.key, user: row.userId, kind: .stillTrying))
        }
        let stored = try await database.read { txn throws(StoreFailure) in
            try txn.query(SignOutNoticeQuery.all, NoBindings()).map(\.notice)
        }
        return notices + stored
    }

    /// Records that the server sign-out of `user`'s `account` could not be tried, to be said until it is dismissed.
    package func addNotice(_ account: AccountKey, user: UserId, kind: SignOutNoticeKind) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(SignOutNoticeWrite.upsert, Parameters(account.rawValue, user.rawValue, kind.rawValue))
        }
    }

    /// Removes `account`'s notice: the person dismissed it.
    package func dismissNotice(_ account: AccountKey) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(SignOutNoticeDelete.byKey, account.rawValue)
        }
    }

    /// Records that `account` owes a server logout at `homeserver` through `api`, begun at `begun` on the Mac's clock,
    /// with no attempt made yet; a repeat of the step after a kill rewrites the same row.
    package func save(_ account: AccountKey, homeserver: HomeserverURL, api: AuthAPI, begun: ServerInstant) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(PendingLogoutWrite.upsert, Parameters(account.rawValue, homeserver.baseText, api.rawValue, begun.milliseconds))
        }
    }

    /// Removes the account's row: the step that writes it found that no server logout is possible after all.
    package func discard(_ account: AccountKey) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(PendingLogoutDelete.byKey, account.rawValue)
        }
    }

    /// Counts one failed attempt with its failure class and returns the attempt number it was; a row an older build wrote
    /// without `begun_at` takes `now` as its beginning. A row another process removed meanwhile (it completed the journal)
    /// is a constraint failure, and the next pass finds the journal finished.
    package func recordFailure(_ account: AccountKey, _ failure: FailureClass, now: ServerInstant) async throws(StoreFailure) -> RetryAttempt {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(PendingLogoutAttempt.failed, Parameters(failure.name.rawValue, now.milliseconds, account.rawValue))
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
    /// lock in one transaction, if the account row still holds `loggingOut(.serverLogout)` at `expected`; with `notice`,
    /// the same transaction records the notice Settings shows until it is dismissed.
    package func complete(_ account: AccountKey, expected: StageSequence, notice: SignOutNoticeKind? = nil) async throws(StoreFailure)
        -> JournalCompletion
    {
        try await database.write { txn throws(StoreFailure) in
            guard let current = try txn.query(RegistryRowQuery.byKey, account.rawValue).first?.account else {
                return .alreadyGone
            }
            guard current.sequence == expected, case .loggingOut(.serverLogout) = current.stage else {
                return .lostRace(current: current)
            }
            if let notice {
                try txn.execute(SignOutNoticeWrite.upsert, Parameters(account.rawValue, current.userId.rawValue, notice.rawValue))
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
    /// When the sign-out began on the Mac's clock; unknown in a row an older build wrote, until its first failed attempt.
    package let begun: ServerInstant?

    /// A row of its parts.
    package init(homeserver: HomeserverURL, api: AuthAPI, attempts: Int64, lastFailure: LastLogoutFailure, begun: ServerInstant? = nil) {
        self.homeserver = homeserver
        self.api = api
        self.attempts = attempts
        self.lastFailure = lastFailure
        self.begun = begun
    }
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

    /// Decodes `homeserver, auth_api, attempts, last_failure, begun_at`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawHomeserver = try row.text(0)
        let api = try row.code(AuthAPI.self, 1)
        let attempts = try row.int64(2)
        let failure = try row.optionalText(3)
        let begun = try row.optionalInt64(4).map(ServerInstant.init(milliseconds:))
        guard let homeserver = try? HomeserverURL(validating: rawHomeserver) else {
            throw row.failure(0, .outOfRange)
        }
        let lastFailure: LastLogoutFailure
        switch failure.map(FailureClassName.init(rawValue:)) {
        case .none: lastFailure = .none
        case .some(.some(let name)): lastFailure = .failed(name)
        case .some(.none): throw row.failure(3, .outOfRange)
        }
        logout = PendingServerLogout(homeserver: homeserver, api: api, attempts: attempts, lastFailure: lastFailure, begun: begun)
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
        "SELECT homeserver, auth_api, attempts, last_failure, begun_at FROM pending_server_logout WHERE account_key = ?"
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Writes one row with no attempt made.
enum PendingLogoutWrite: StoreStatement {
    /// Insert or replace.
    case upsert

    /// Key, homeserver, API code, Mac clock ms of the sign-out.
    typealias Bindings = Parameters<String, String, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO pending_server_logout (account_key, homeserver, auth_api, attempts, last_failure, begun_at)
        VALUES (?, ?, ?, 0, NULL, ?)
        """
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Counts a failed attempt.
enum PendingLogoutAttempt: StoreStatement {
    /// `attempts + 1` and the failure class.
    case failed

    /// Failure class name, Mac clock ms now, key.
    typealias Bindings = Parameters<String, Int64, String>

    /// The SQL.
    var sql: StaticString {
        "UPDATE pending_server_logout SET attempts = attempts + 1, last_failure = ?, begun_at = COALESCE(begun_at, ?) WHERE account_key = ?"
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

/// What Settings says about one account's server sign-out (EI 1.11, H-4).
package struct SignOutNotice: Sendable, Hashable {
    /// The signed-out account.
    package let account: AccountKey
    /// Its user.
    package let user: UserId
    /// What the notice says.
    package let kind: SignOutNoticeKind

    /// A notice of its parts.
    package init(account: AccountKey, user: UserId, kind: SignOutNoticeKind) {
        self.account = account
        self.user = user
        self.kind = kind
    }
}

/// What a sign-out notice says; every case but `stillTrying` is stored until dismissed (`server_logout_notice.kind`).
package enum SignOutNoticeKind: Int64, Sendable, Hashable, CaseIterable {
    /// The server still lists the session and Fabric keeps trying (never stored: read from the owed row).
    case stillTrying = 0
    /// Fabric stopped trying: thirty days passed, or the person pressed Stop Trying; the kept tokens are destroyed.
    case gaveUp = 1
    /// The sign-out could not even try: the credentials could not be read (the sealing key missing, the row unreadable).
    case couldNotTry = 2
    /// The session's token expired and nothing on this Mac can renew it or end it (an OAuth session whose server named
    /// no revocation endpoint).
    case notFromThisMac = 3
}

/// One decoded `server_logout_notice` row.
struct SignOutNoticeRow: SQLRowDecodable, Sendable {
    /// The notice.
    let notice: SignOutNotice

    /// Decodes `account_key, user_id, kind`; a kind this build does not know reads as gave up.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let account: AccountKey
        let user: UserId
        do {
            account = try AccountKey(try row.text(0))
            user = try UserId(try row.text(1))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        notice = SignOutNotice(account: account, user: user, kind: SignOutNoticeKind(rawValue: try row.int64(2)) ?? .gaveUp)
    }
}

/// Reads every notice.
enum SignOutNoticeQuery: StoreQuery {
    /// Every row, by user.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The decoded row.
    typealias Row = SignOutNoticeRow

    /// The SQL.
    var sql: StaticString { "SELECT account_key, user_id, kind FROM server_logout_notice ORDER BY user_id" }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Writes one notice.
enum SignOutNoticeWrite: StoreStatement {
    /// Insert or replace.
    case upsert

    /// Key, user, kind code.
    typealias Bindings = Parameters<String, String, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO server_logout_notice (account_key, user_id, kind) VALUES (?, ?, ?)" }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Deletes one notice.
enum SignOutNoticeDelete: StoreStatement {
    /// The notice of one account.
    case byKey

    /// The account key.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM server_logout_notice WHERE account_key = ?" }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}
