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

    /// The database (internal so the store's extensions in other files, such as the health-notice records, reach it).
    let database: SharedDatabase
    /// Whether opening recreated a damaged file.
    package nonisolated let opening: AgentFileOpening
    /// Whether this file succeeds a damaged one, which decides whether its identity comes with a `history_reset` row
    /// (agent access 11).
    nonisolated let lineage: AgentFileLineage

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
            return AgentStatusStore(database: database, opening: .opened, lineage: AgentFileLineage.of(paths.agentStore))
        case .recreated(let database, _):
            Log.platform.fault("agent.sqlite was damaged; renamed aside and recreated")
            return AgentStatusStore(database: database, opening: .recreated, lineage: .succeedsDamagedFile)
        }
    }

    /// A store over an open database.
    private init(database: SharedDatabase, opening: AgentFileOpening, lineage: AgentFileLineage) {
        self.database = database
        self.opening = opening
        self.lineage = lineage
    }

    /// The file's identity, written when the file is first used (and after every recreation).
    package func fileID() async throws(StoreFailure) -> AgentFileID {
        let fresh = RuntimeRandom.sixteenBytes()
        let lineage = lineage
        let bytes = try await database.write { txn throws(StoreFailure) in
            try Self.ensureIdentity(&txn, fresh: fresh, lineage: lineage)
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

    /// Writes `account`'s ownership and health; a row that already holds them is not written, so a health that changes
    /// only between values the row stores alike (healthy and catching up are both clear) writes nothing.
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

    /// Appends an activation request and returns its sequence number. The file's identity is written in the same
    /// transaction when it is missing (a new or recreated file), by the file's writer: a UI names consumed requests by
    /// (`file_id`, `seq`), so no request may exist in a file without an identity (PN 1.8.7, 1.10.2).
    package func appendActivation(_ url: ActivationURL) async throws(StoreFailure) -> ActivationSequence {
        let text = url.text
        let fresh = RuntimeRandom.sixteenBytes()
        let lineage = lineage
        let seq = try await database.write { txn throws(StoreFailure) in
            try Self.ensureIdentity(&txn, fresh: fresh, lineage: lineage)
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
