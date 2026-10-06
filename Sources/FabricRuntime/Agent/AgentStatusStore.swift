package import FabricCore
package import FabricNotify
package import FabricStore
internal import Foundation
internal import os

/// `agent.sqlite` as the runtime uses it (PN 1.10.2, 1.8.7): written only by the agent singleton (the holder of
/// `agent.lock`), read by the app.
///
/// The agent writes its status at start and whenever it changes, per account its ownership and health, the yield
/// liveness the app's escalation reads, and the one persisted count of PN 1.10.2: consecutive ownerships of one
/// account that ended by the process dying at one sync position and build before a final segment committed. Its
/// relay appends activation requests and deletes them 30 s later. A damaged file is renamed aside and recreated
/// with a new `agent_file.file_id` (`CorruptionPolicy.recreate`), and the agent rewrites its rows from its live
/// state; the crash-loop count then restarts at zero, which costs at most three more attempts.
///
/// ```swift
/// let store = try await AgentStatusStore.open(paths, profile: .agent)
/// let starts = try await store.recordOwnershipStart(key, position: digest, build: build)
/// if starts >= AgentStatusStore.crashLoopLimit { blockAccount(key) }
/// ```
package actor AgentStatusStore {
    /// Ownerships dying at one position after which the agent stops acquiring the account (PN 1.10.2).
    package static let crashLoopLimit = 3

    /// The database.
    private let database: SharedDatabase
    /// Whether opening recreated a damaged file.
    package nonisolated let opening: AgentFileOpening

    /// Opens (creating if missing) `agent.sqlite` under `paths`.
    package static func open(_ paths: FabricPaths, profile: ConnectionProfile) async throws(StoreFailure) -> AgentStatusStore {
        let modules: SchemaModuleSet
        do {
            modules = try SchemaModuleSet.agentStatus
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "agent module set: \(error)"))
        }
        switch try await SharedDatabase.open(paths.agentStore, kind: .agentStatus, modules: modules, profile: profile) {
        case .opened(let database):
            return AgentStatusStore(database: database, opening: .opened)
        case .recreated(let database, _):
            Log.platform.fault("agent.sqlite was damaged; renamed aside and recreated")
            return AgentStatusStore(database: database, opening: .recreated)
        }
    }

    /// A store over an open database.
    private init(database: SharedDatabase, opening: AgentFileOpening) {
        self.database = database
        self.opening = opening
    }

    /// The file's identity, written when the file is first used (and after every recreation).
    package func fileID() async throws(StoreFailure) -> AgentFileID {
        let fresh = RuntimeRandom.sixteenBytes()
        let bytes = try await database.write { txn throws(StoreFailure) in
            try txn.execute(AgentFileStatement.insertIfMissing, fresh)
            return try txn.query(AgentFileQuery.current, NoBindings()).first ?? fresh
        }
        return AgentFileID(bytes: bytes)
    }

    /// Writes the status row.
    package func writeStatus(_ status: AgentStatus) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(
                AgentStatusStatement.upsert,
                Parameters(status.build.bytes, status.diskBuild.bytes, Int64(status.pid), status.instance, status.phase.rawValue, status.authorization.rawValue))
        }
    }

    /// The status row, absent before the agent's first write.
    package func status() async throws(StoreFailure) -> AgentStatusRead {
        try await database.read { txn throws(StoreFailure) in
            try txn.query(AgentStatusQuery.current, NoBindings()).first.map(AgentStatusRead.reported) ?? .notReported
        }
    }

    /// Records the start of an ownership of `account` at `position` by `build` and returns the count of consecutive
    /// such ownerships (PN 1.10.2): incremented when the position and build are unchanged, else 1.
    package func recordOwnershipStart(_ account: AccountKey, position: SyncPositionDigest, build: BuildStamp) async throws(StoreFailure) -> Int {
        let key = Array(account.rawValue.utf8)
        return try await database.write { txn throws(StoreFailure) in
            try txn.execute(AgentAccountKeyStatement.ensure, key)
            let current = try txn.query(AgentCatchUpQuery.byAccount, key).first
            let starts: Int64 =
                switch current {
                case .some(let row) where row.position == position.bytes && row.build == build.bytes: min(row.starts, Int64(Int32.max)) + 1
                case .some, .none: 1
                }
            try txn.execute(AgentCatchUpStatement.set, Parameters(position.bytes, build.bytes, starts, key))
            return Int(starts)
        }
    }

    /// The crash-loop count of `account`.
    package func catchUpRecord(of account: AccountKey) async throws(StoreFailure) -> CatchUpRecord {
        let key = Array(account.rawValue.utf8)
        return try await database.read { txn throws(StoreFailure) in
            guard let row = try txn.query(AgentCatchUpQuery.byAccount, key).first, let position = row.position, let build = row.build else {
                return .none
            }
            return .counting(CatchUpCount(position: position, build: BuildStamp(bytes: build), starts: Int(row.starts)))
        }
    }

    /// Clears `account`'s count: its ownership committed a final segment, or ended in order (a yield of any reason).
    package func clearCatchUp(_ account: AccountKey) async throws(StoreFailure) {
        let key = Array(account.rawValue.utf8)
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(AgentAccountKeyStatement.clearCatchUp, key)
        }
    }

    /// Writes `account`'s ownership and health.
    package func writeAccount(_ account: AccountKey, ownership: OwnershipCode, problem: SourceReport) async throws(StoreFailure) {
        let key = Array(account.rawValue.utf8)
        let health: Int64
        let code: String?
        switch problem {
        case .clear:
            health = 1
            code = nil
        case .problem(let value):
            health = 2
            code = value.code
        }
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(AgentAccountKeyStatement.ensure, key)
            try txn.execute(AgentStateStatement.set, Parameters(ownership.rawValue, health, code, key))
        }
    }

    /// Bumps `account`'s yield liveness (a byte or a committed segment of the response a yielding agent finishes).
    package func bumpYieldLiveness(_ account: AccountKey) async throws(StoreFailure) {
        let key = Array(account.rawValue.utf8)
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(AgentAccountKeyStatement.ensure, key)
            try txn.execute(AgentAccountKeyStatement.bumpLiveness, key)
        }
    }

    /// `account`'s yield liveness counter (0 before any bump).
    package func yieldLivenessCounter(of account: AccountKey) async throws(StoreFailure) -> Int64 {
        let key = Array(account.rawValue.utf8)
        return try await database.read { txn throws(StoreFailure) in
            try txn.query(AgentLivenessQuery.byAccount, key).first ?? 0
        }
    }

    /// Appends an activation request and returns its sequence number.
    package func appendActivation(_ url: ActivationURL) async throws(StoreFailure) -> ActivationSequence {
        let text = url.text
        let seq = try await database.write { txn throws(StoreFailure) in
            try txn.execute(ActivationAppendStatement.append, text)
            return try txn.query(ActivationNewestQuery.newest, NoBindings()).first ?? 0
        }
        return ActivationSequence(value: seq)
    }

    /// Deletes one activation request.
    package func deleteActivation(_ seq: ActivationSequence) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(ActivationDeleteStatement.one, seq.value)
        }
    }

    /// Deletes every activation request (the agent's start).
    package func deleteAllActivations() async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(ActivationDeleteAllStatement.all, NoBindings())
        }
    }

    /// The activation requests newer than `seq`, oldest first.
    package func activations(after seq: ActivationSequence) async throws(StoreFailure) -> [ActivationRow] {
        try await database.read { txn throws(StoreFailure) in
            try txn.query(ActivationAfterQuery.after, seq.value)
        }
    }
}

/// Whether opening `agent.sqlite` recreated it.
package enum AgentFileOpening: Sendable, Equatable {
    /// Opened as it was.
    case opened
    /// Found damaged, renamed aside and recreated empty: the agent rewrites its rows (PN 1.10.2).
    case recreated
}

/// The identity of one incarnation of `agent.sqlite`: a recreated file has a new one, which resets every UI's
/// consumed activation position (PN 1.8.7).
package struct AgentFileID: Sendable, Hashable {
    /// The 16 bytes.
    package let bytes: [UInt8]
}

/// The agent singleton's status row (PN 1.10.2).
package struct AgentStatus: Sendable, Equatable {
    /// The running build.
    package let build: BuildStamp
    /// The build found on disk at the last check.
    package let diskBuild: BuildStamp
    /// The process.
    package let pid: Int32
    /// Sixteen random bytes per process start, which the holder record echoes.
    package let instance: [UInt8]
    /// The phase.
    package let phase: AgentPhaseCode
    /// The permission the agent last read.
    package let authorization: PresenterAuthorization

    /// A status from its parts.
    package init(build: BuildStamp, diskBuild: BuildStamp, pid: Int32, instance: [UInt8], phase: AgentPhaseCode, authorization: PresenterAuthorization) {
        self.build = build
        self.diskBuild = diskBuild
        self.pid = pid
        self.instance = instance
        self.phase = phase
        self.authorization = authorization
    }
}

/// What the app read of the agent's status.
package enum AgentStatusRead: Sendable, Equatable {
    /// No agent has written a status into this file.
    case notReported
    /// The row.
    case reported(AgentStatusRow)
}

/// The status row as read; the phase may be a code a newer build wrote.
package struct AgentStatusRow: Sendable, Equatable, SQLRowDecodable {
    /// The running build.
    package let build: BuildStamp
    /// The build on disk at the last check.
    package let diskBuild: BuildStamp
    /// The process.
    package let pid: Int32
    /// The process instance.
    package let instance: [UInt8]
    /// The phase, or the code of one this build does not know (backbone 3.8: never corruption).
    package let phase: AgentPhaseReading
    /// The permission code as written.
    package let authorization: Int64

    /// Decodes `build_id, disk_build_id, pid, instance_id, phase, authorization`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        build = BuildStamp(bytes: try row.blob(0))
        diskBuild = BuildStamp(bytes: try row.blob(1))
        guard let pid = Int32(exactly: try row.int64(2)) else {
            throw row.failure(2, .outOfRange)
        }
        self.pid = pid
        instance = try row.blob(3)
        let code = try row.int64(4)
        phase = AgentPhaseCode(rawValue: code).map(AgentPhaseReading.known) ?? .unrecognized(code)
        authorization = try row.int64(5)
    }
}

/// `agent_status.phase` (PN 1.2.4 `AgentPhase`, the dormant reason folded in).
package enum AgentPhaseCode: Int64, Sendable, Equatable, CaseIterable {
    /// Taking `agent.lock`.
    case launching = 1
    /// Dormant: background delivery off.
    case dormantUserTurnedOff = 2
    /// Dormant: no initialised account.
    case dormantNoAccounts = 3
    /// Dormant: not the registered copy.
    case dormantNotTheRegisteredCopy = 4
    /// Running: accounts loaded.
    case running = 5
    /// `SIGTERM` received: stopping.
    case stopping = 6
}

/// A phase as read: a newer build may write a code this build does not know.
package enum AgentPhaseReading: Sendable, Equatable {
    /// A phase this build knows.
    case known(AgentPhaseCode)
    /// A code a newer build wrote; registration verification never accepts it as running.
    case unrecognized(Int64)
}

/// `agent_account.ownership` (backbone 3.3 `OwnershipState`).
package enum OwnershipCode: Int64, Sendable, Equatable, CaseIterable {
    /// Observing.
    case observing = 1
    /// Acquiring.
    case acquiring = 2
    /// Owning.
    case owning = 3
    /// Yielding.
    case yielding = 4
}

/// An account's crash-loop count (PN 1.10.2).
package enum CatchUpRecord: Sendable, Equatable {
    /// No ownership of this account died before its final segment.
    case none
    /// This many consecutive ownerships died at this position and build.
    case counting(CatchUpCount)
}

/// The persisted count of consecutive ownerships that died at one position and build.
package struct CatchUpCount: Sendable, Equatable {
    /// The store's `SyncPositionDigest` bytes at those ownerships.
    package let position: [UInt8]
    /// The build that owned.
    package let build: BuildStamp
    /// How many.
    package let starts: Int
}

/// An activation request's sequence number.
package struct ActivationSequence: Sendable, Hashable, Comparable {
    /// The value; 0 means before every request.
    package let value: Int64

    /// Before every request.
    package static let start = ActivationSequence(value: 0)

    /// A sequence number.
    package init(value: Int64) {
        self.value = value
    }

    /// Orders by value.
    package static func < (lhs: ActivationSequence, rhs: ActivationSequence) -> Bool { lhs.value < rhs.value }
}

/// One activation request.
package struct ActivationRow: Sendable, Equatable, SQLRowDecodable {
    /// Its sequence number.
    package let seq: ActivationSequence
    /// The URL text.
    package let url: String

    /// Decodes `seq, url`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        seq = ActivationSequence(value: try row.int64(0))
        url = try row.text(1)
    }
}

/// The catch-up columns of an account row.
struct CatchUpRow: Sendable, SQLRowDecodable {
    /// The position digest.
    let position: [UInt8]?
    /// The build.
    let build: [UInt8]?
    /// The count.
    let starts: Int64

    /// Decodes `catch_up_position, catch_up_build, catch_up_starts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        position = try row.optionalBlob(0)
        build = try row.optionalBlob(1)
        starts = try row.int64(2)
    }
}

/// Writes of `agent_file`.
enum AgentFileStatement: StoreStatement {
    /// Inserts the file's identity unless it exists.
    case insertIfMissing

    /// The 16 bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "INSERT INTO agent_file (id, file_id) VALUES (1, ?) ON CONFLICT (id) DO NOTHING" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Reads of `agent_file`.
enum AgentFileQuery: StoreQuery {
    /// The identity.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT file_id FROM agent_file WHERE id = 1" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Writes of `agent_status`.
enum AgentStatusStatement: StoreStatement {
    /// Inserts or replaces the row.
    case upsert

    /// Build, disk build, pid, instance, phase, authorization.
    typealias Bindings = Parameters<[UInt8], [UInt8], Int64, [UInt8], Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO agent_status (id, build_id, disk_build_id, pid, instance_id, phase, authorization) VALUES (1, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (id) DO UPDATE SET build_id = excluded.build_id, disk_build_id = excluded.disk_build_id, pid = excluded.pid,
          instance_id = excluded.instance_id, phase = excluded.phase, authorization = excluded.authorization
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Reads of `agent_status`.
enum AgentStatusQuery: StoreQuery {
    /// The row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = AgentStatusRow

    /// The SQL.
    var sql: StaticString { "SELECT build_id, disk_build_id, pid, instance_id, phase, authorization FROM agent_status WHERE id = 1" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Writes of `agent_account` keyed by the account alone.
enum AgentAccountKeyStatement: StoreStatement {
    /// Creates the account's row as observing and healthy unless it exists.
    case ensure
    /// Clears the catch-up columns.
    case clearCatchUp
    /// Bumps the yield liveness.
    case bumpLiveness

    /// The account key bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .ensure:
            "INSERT INTO agent_account (account_key, ownership, health) VALUES (?, 1, 1) ON CONFLICT (account_key) DO NOTHING"
        case .clearCatchUp:
            "UPDATE agent_account SET catch_up_position = NULL, catch_up_build = NULL, catch_up_starts = 0 WHERE account_key = ?"
        case .bumpLiveness:
            "UPDATE agent_account SET yield_liveness = yield_liveness + 1 WHERE account_key = ?"
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Sets an account's catch-up columns.
enum AgentCatchUpStatement: StoreStatement {
    /// The update.
    case set

    /// Position, build, count, account key.
    typealias Bindings = Parameters<[UInt8], [UInt8], Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE agent_account SET catch_up_position = ?, catch_up_build = ?, catch_up_starts = ? WHERE account_key = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Sets an account's ownership and health.
enum AgentStateStatement: StoreStatement {
    /// The update.
    case set

    /// Ownership code, health, problem code, account key.
    typealias Bindings = Parameters<Int64, Int64, String?, [UInt8]>

    /// The SQL.
    var sql: StaticString { "UPDATE agent_account SET ownership = ?, health = ?, problem = ? WHERE account_key = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Reads of the crash-loop count.
enum AgentCatchUpQuery: StoreQuery {
    /// One account's columns.
    case byAccount

    /// The account key bytes.
    typealias Bindings = [UInt8]
    /// The columns.
    typealias Row = CatchUpRow

    /// The SQL.
    var sql: StaticString { "SELECT catch_up_position, catch_up_build, catch_up_starts FROM agent_account WHERE account_key = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Reads of the yield liveness.
enum AgentLivenessQuery: StoreQuery {
    /// One account's counter.
    case byAccount

    /// The account key bytes.
    typealias Bindings = [UInt8]
    /// The counter.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT yield_liveness FROM agent_account WHERE account_key = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Appends an activation request.
enum ActivationAppendStatement: StoreStatement {
    /// The insert.
    case append

    /// The URL text.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "INSERT INTO activation_request (url) VALUES (?)" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Deletes one activation request.
enum ActivationDeleteStatement: StoreStatement {
    /// The delete.
    case one

    /// The sequence number.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "DELETE FROM activation_request WHERE seq = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Deletes every activation request.
enum ActivationDeleteAllStatement: StoreStatement {
    /// The delete.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM activation_request" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The newest activation request's sequence number.
enum ActivationNewestQuery: StoreQuery {
    /// The read.
    case newest

    /// No parameters.
    typealias Bindings = NoBindings
    /// The sequence number.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT seq FROM activation_request ORDER BY seq DESC LIMIT 1" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The activation requests after a sequence number.
enum ActivationAfterQuery: StoreQuery {
    /// The read.
    case after

    /// The sequence number.
    typealias Bindings = Int64
    /// The request.
    typealias Row = ActivationRow

    /// The SQL.
    var sql: StaticString { "SELECT seq, url FROM activation_request WHERE seq > ? ORDER BY seq" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}
