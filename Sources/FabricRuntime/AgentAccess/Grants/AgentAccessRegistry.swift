internal import FabricAccount
package import FabricCore
internal import FabricJSON
package import FabricStore
internal import os

/// The registry's `agent_access` module as both roles open it (agent access 4.3): a connection of its own on
/// `registry.sqlite` with the registry's modules, PN's `device_preference` and agent access's module. The agent only
/// reads; the app writes through `AccessGrantWriter`, which is the only caller of the write methods (they are
/// module-internal, so no other target can write a grant).
///
/// ```swift
/// let registry = try await AgentAccessRegistry.open(paths, profile: .agent)
/// let generation = try await registry.generation()      // one indexed read per request
/// let snapshot = try await registry.snapshot()          // only when the generation moved
/// ```
package actor AgentAccessRegistry {
    /// How many step answers the module keeps (the agent trims its closed steps past the same count).
    package static let retainedStepAnswers = 1_024

    /// The database.
    let database: SharedDatabase

    /// Opens (creating the module's tables if missing) `registry.sqlite` under `paths`.
    package static func open(_ paths: FabricPaths, profile: ConnectionProfile) async throws(StoreFailure) -> AgentAccessRegistry {
        let modules: SchemaModuleSet
        do {
            modules = try SchemaModuleSet.registryWithAgentAccess
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "agent access registry module set: \(error)"))
        }
        let opening = try await SharedDatabase.open(paths.registry, kind: .registry, modules: modules, profile: profile)
        return AgentAccessRegistry(database: opening.database)
    }

    /// A registry over an open database.
    private init(database: SharedDatabase) {
        self.database = database
    }

    /// The module generation; 0 before the first write.
    package func generation() async throws(StoreFailure) -> Int64 {
        try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessGenerationQuery.current, NoBindings()).first ?? 0
        }
    }

    /// The agent access preference (agent access 2.3): `off` turns every grant off; an absent row is `on`, and an
    /// unrecognised code reads as `off`, since a code this build does not know cannot be assumed to grant.
    package func accessPreference() async throws(StoreFailure) -> AgentAccessPreference {
        let code = try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessPreferenceQuery.current, NoBindings()).first
        }
        guard let code else {
            return .on
        }
        return AgentAccessPreference(rawValue: code) ?? .off
    }

    /// The module's clients and grants on one snapshot. A client row whose code does not decode is left out (a later
    /// build's code, or damage), and so are grant rows whose keys do not decode.
    package func snapshot() async throws(StoreFailure) -> AccessRegistrySnapshot {
        try await database.read { txn throws(StoreFailure) in
            let generation = try txn.query(AccessGenerationQuery.current, NoBindings()).first ?? 0
            let clients = try txn.query(AccessClientQuery.all, NoBindings()).compactMap(Self.record(of:))
            let grants = try txn.query(AccessGrantQuery.all, NoBindings()).compactMap(\.row)
            return AccessRegistrySnapshot(generation: generation, clients: clients, grants: grants)
        }
    }

    /// Whether at least one grant row names `account` (the arrival journal's switch, 8.2).
    package func hasGrantRows(for account: AccountKey) async throws(StoreFailure) -> Bool {
        try await database.read { txn throws(StoreFailure) in
            try (txn.query(AccessGrantPresenceQuery.rows, Array(account.rawValue.utf8)).first ?? 0) > 0
        }
    }

    /// The answers recorded for `step`, newest first.
    package func stepAnswers(_ step: StepID) async throws(StoreFailure) -> [ControlRequest] {
        try await database.read { txn throws(StoreFailure) in
            Self.requests(of: try txn.query(AccessControlAnswerQuery.byStep, step.bytes))
        }
    }

    /// Every clear and forget request, oldest first.
    package func controlRequests() async throws(StoreFailure) -> [ControlRequest] {
        try await database.read { txn throws(StoreFailure) in
            Self.requests(of: try txn.query(AccessControlRequestQuery.all, NoBindings()))
        }
    }

    // MARK: - Writes (AccessGrantWriter only)

    /// Writes one client's decision and its grant rows in one transaction that moves the generation from `expected` to
    /// the next, or writes nothing when another writer moved it first: `grants` replace every grant row of the client,
    /// each body already sealed for its row at the next generation.
    func writeClient(
        _ identity: ClientIdentity, decision: ClientDecision, grants: [AccountKey: [UInt8]], expecting expected: Int64
    ) async throws(StoreFailure) -> ModuleWrite {
        let code = (try? CanonicalJSON.encode(identity.code.jsonValue())).map { String(decoding: $0, as: UTF8.self) }
            ?? String(decoding: identity.code.jsonValue().encoded(), as: UTF8.self)
        let key = identity.key
        return try await database.write { txn throws(StoreFailure) in
            guard let generation = try Self.advance(&txn, from: expected) else {
                return .generationMoved
            }
            try txn.execute(
                AccessClientStatement.upsert,
                Parameters(key.bytes, code, identity.kind.rawValue, identity.displayName, identity.iconPath, decision.rawValue, generation))
            try txn.execute(AccessClientDelete.grants, key.bytes)
            for (account, sealed) in grants {
                try txn.execute(AccessGrantStatement.upsert, Parameters(key.bytes, Array(account.rawValue.utf8), generation, sealed))
            }
            return .written(generation)
        }
    }

    /// How many `forget_client` requests are kept (the newest; the agent applies each at its next change of access).
    static let retainedForgets: Int64 = 64

    /// Deletes one client's row and grants in one transaction that moves the generation from `expected`; with `file`,
    /// the same transaction writes the `forget_client` request for `file` (Remove…, 4.6) at the generation it moved to,
    /// so the agent deletes the client's request rows and the app leaves Settings › Agents until it asks again. `macs`
    /// computes one MAC per covered account over that request.
    func deleteClient(
        _ client: ClientKey, expecting expected: Int64, forgetting file: AgentFileID? = nil,
        macs: @Sendable (ControlRequest) throws(StoreFailure) -> [AccountKey: AccessMAC] = { _ throws(StoreFailure) in [:] }
    ) async throws(StoreFailure) -> ModuleWrite {
        let id = ControlRequestID.random()
        return try await database.write { txn throws(StoreFailure) in
            guard let generation = try Self.advance(&txn, from: expected) else {
                return .generationMoved
            }
            try txn.execute(AccessClientDelete.grants, client.bytes)
            try txn.execute(AccessClientDelete.client, client.bytes)
            if let file {
                let unsigned = ControlRequest(id: id, action: .forgetClient(file: file, client: client), generation: generation, macs: [:])
                try Self.insertControl(ControlRequest(id: id, action: unsigned.action, generation: generation, macs: try macs(unsigned)), in: &txn)
            }
            return .written(generation)
        }
    }

    /// Forget All Apps (4.6, 11) in one transaction that moves the generation from `expected`: deletes every client and
    /// grant row and writes the `forget_all` request naming the generation this same transaction moved to, so the
    /// request is current when it lands and only a later write to the module can make it stale. `macs` computes one MAC
    /// per covered account over the request at that generation. Nothing is written when another writer moved the
    /// generation first.
    func forgetEveryClient(
        _ id: ControlRequestID, file: AgentFileID, expecting expected: Int64,
        macs: @Sendable (ControlRequest) throws(StoreFailure) -> [AccountKey: AccessMAC]
    ) async throws(StoreFailure) -> ModuleWrite {
        try await database.write { txn throws(StoreFailure) in
            guard let generation = try Self.advance(&txn, from: expected) else {
                return .generationMoved
            }
            try txn.execute(AccessModuleClear.grants, NoBindings())
            try txn.execute(AccessModuleClear.clients, NoBindings())
            let unsigned = ControlRequest(id: id, action: .forgetAll(file: file), generation: generation, macs: [:])
            try Self.insertControl(ControlRequest(id: id, action: unsigned.action, generation: generation, macs: try macs(unsigned)), in: &txn)
            return .written(generation)
        }
    }

    /// Moves the generation from `expected` to the next inside `txn`; `nil` when it is not `expected`.
    private static func advance(_ txn: inout DatabaseTransaction, from expected: Int64) throws(StoreFailure) -> Int64? {
        let stored = try txn.query(AccessGenerationQuery.current, NoBindings()).first ?? 0
        guard stored == expected else {
            return nil
        }
        try txn.execute(AccessGenerationStatement.bump, NoBindings())
        return stored + 1
    }

    /// Writes a step answer with its MAC; the generation is not bumped, because an answer changes no grant and must not
    /// make a pending clear or forget name an old generation.
    func writeStepAnswer(_ id: ControlRequestID, step: StepID, answer: StepAnswer, mac: AccessMAC, account: AccountKey) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            let generation = try txn.query(AccessGenerationQuery.current, NoBindings()).first ?? 0
            try txn.execute(
                AccessControlStatement.insert,
                Parameters(id.bytes, Int64(1), generation, Optional(step.bytes), Optional(answer.code), [UInt8]?.none, Int64?.none, [UInt8]?.none))
            try txn.execute(AccessControlMACStatement.insert, Parameters(id.bytes, Array(account.rawValue.utf8), mac.bytes))
            try txn.execute(AccessControlTrim.stepAnswers, Int64(Self.retainedStepAnswers))
            try txn.execute(AccessControlOrphans.macs, NoBindings())
        }
    }

    /// Writes a clear or forget request in one transaction that bumps the generation and names the new one; `macs`
    /// computes one MAC per covered account over the request at that generation. Replaces any earlier request of the
    /// same kind. Answers the request as written.
    func writeControl(
        _ id: ControlRequestID, action: ControlAction, macs: @Sendable (ControlRequest) throws(StoreFailure) -> [AccountKey: AccessMAC]
    ) async throws(StoreFailure) -> ControlRequest {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(AccessGenerationStatement.bump, NoBindings())
            let generation = try txn.query(AccessGenerationQuery.current, NoBindings()).first ?? 1
            let unsigned = ControlRequest(id: id, action: action, generation: generation, macs: [:])
            let request = ControlRequest(id: id, action: action, generation: generation, macs: try macs(unsigned))
            try Self.insertControl(request, in: &txn)
            return request
        }
    }

    /// Inserts a clear or forget request with its MACs inside `txn`, replacing any earlier request of its kind.
    private static func insertControl(_ request: ControlRequest, in txn: inout DatabaseTransaction) throws(StoreFailure) {
        let file: [UInt8]
        let before: Int64?
        var client: [UInt8]?
        switch request.action {
        case .stepAnswer:
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a step answer is not a control request"))
        case .clearActivity(let agentFile, let seq):
            file = agentFile.bytes
            before = seq
            try txn.execute(AccessControlTrim.requestsOfKind, request.action.code)
        case .forgetAll(let agentFile):
            file = agentFile.bytes
            before = nil
            try txn.execute(AccessControlTrim.requestsOfKind, request.action.code)
        case .forgetClient(let agentFile, let key):
            file = agentFile.bytes
            before = nil
            client = key.bytes
            try txn.execute(AccessControlForgetTrim.ofClient, .client(key.bytes))
        }
        try txn.execute(
            AccessControlStatement.insert,
            Parameters(request.id.bytes, request.action.code, request.generation, [UInt8]?.none, Int64?.none, Optional(file), before, client))
        try txn.execute(AccessControlForgetTrim.keepNewest, .count(retainedForgets))
        try txn.execute(AccessControlOrphans.macs, NoBindings())
        for (account, mac) in request.macs {
            try txn.execute(AccessControlMACStatement.insert, Parameters(request.id.bytes, Array(account.rawValue.utf8), mac.bytes))
        }
    }

    // MARK: - Decoding

    /// The record of a stored client row; `nil` when its code, kind or decision does not decode.
    private static func record(of row: AccessClientRow) -> AccessClientRecord? {
        guard let document = try? JSONDocument.parse(Array(row.code.utf8)), let code = try? ClientCode(json: document.root),
            let kind = ClientHostKind(rawValue: row.kind), let decision = ClientDecision(rawValue: row.state)
        else {
            return nil
        }
        return AccessClientRecord(
            identity: ClientIdentity(code: code, kind: kind, displayName: row.displayName, iconPath: row.iconPath), decision: decision,
            generation: row.generation)
    }

    /// The requests of rows joined with their MACs, in row order; a row whose columns do not decode is left out.
    private static func requests(of rows: [AccessControlStoredRow]) -> [ControlRequest] {
        var order: [[UInt8]] = []
        var parts: [[UInt8]: (action: ControlAction, generation: Int64, macs: [AccountKey: AccessMAC])] = [:]
        for row in rows {
            if parts[row.id] == nil {
                guard let action = action(of: row) else {
                    continue
                }
                order.append(row.id)
                parts[row.id] = (action, row.generation, [:])
            }
            if let account = row.account.flatMap({ try? AccountKey(String(decoding: $0, as: UTF8.self)) }),
                let mac = row.mac.flatMap({ try? AccessMAC(bytes: $0) })
            {
                parts[row.id]?.macs[account] = mac
            }
        }
        return order.compactMap { id in
            guard let part = parts[id], let requestID = try? ControlRequestID(bytes: id) else {
                return nil
            }
            return ControlRequest(id: requestID, action: part.action, generation: part.generation, macs: part.macs)
        }
    }

    /// The action of one stored row.
    private static func action(of row: AccessControlStoredRow) -> ControlAction? {
        switch row.kind {
        case 1:
            guard let step = row.step.flatMap({ try? StepID(bytes: $0) }), let answer = row.answer.flatMap(StepAnswer.init(code:)) else {
                return nil
            }
            return .stepAnswer(step, answer)
        case 2:
            guard let file = row.file, file.count == 16, let before = row.beforeSeq else {
                return nil
            }
            return .clearActivity(file: AgentFileID(bytes: file), beforeSeq: before)
        case 3:
            guard let file = row.file, file.count == 16 else {
                return nil
            }
            return .forgetAll(file: AgentFileID(bytes: file))
        case 4:
            guard let file = row.file, file.count == 16, let client = row.client.flatMap({ try? ClientKey(bytes: $0) }) else {
                return nil
            }
            return .forgetClient(file: AgentFileID(bytes: file), client: client)
        default:
            return nil
        }
    }
}

/// What a compare-and-set write of the module did.
enum ModuleWrite: Sendable, Hashable {
    /// Written at this generation.
    case written(Int64)
    /// Another writer moved the generation first; nothing was written.
    case generationMoved
}

/// The module's clients and grant rows as one snapshot read them (agent access 4.3).
package struct AccessRegistrySnapshot: Sendable, Hashable {
    /// The module generation.
    package let generation: Int64
    /// The clients whose rows decode.
    package let clients: [AccessClientRecord]
    /// The grant rows whose keys decode, bodies still sealed.
    package let grants: [StoredGrantRow]
}

/// The key a grant body is sealed for: its client, account and generation (agent access 4.3).
struct StoredGrantRowKey: Sendable {
    /// The client.
    let client: ClientKey
    /// The account.
    let account: AccountKey
    /// The generation.
    let generation: Int64

    /// The row key of the body's associated data.
    var rowKey: [UInt8] {
        StoredGrantRow(client: client, account: account, generation: generation, body: []).bodyRowKey
    }
}

/// The sealed column of grant bodies: associated data `agent_access|access_grant|body|<row key>` (4.3).
extension SealedColumn {
    /// `agent_access.access_grant.body`.
    package static let grantBody = SealedColumn(module: .agentAccess, table: "access_grant", column: "body")
}
