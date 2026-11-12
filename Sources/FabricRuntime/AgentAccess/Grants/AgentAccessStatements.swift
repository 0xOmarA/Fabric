internal import FabricCore
internal import FabricStore

/// The module generation (agent access 4.3): one indexed read per request.
enum AccessGenerationQuery: StoreQuery {
    /// The one row's generation.
    case current

    /// None.
    typealias Bindings = NoBindings
    /// The generation.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT generation FROM access_module WHERE singleton = 1" }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Bumps the module generation inside the writing transaction, which `BEGIN IMMEDIATE` serialises against every other
/// writer, so two app windows that race each get their own generation.
enum AccessGenerationStatement: StoreStatement {
    /// Writes generation 1, or adds one to the stored generation.
    case bump

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO access_module (singleton, generation) VALUES (1, 1) ON CONFLICT (singleton) DO UPDATE SET generation = generation + 1"
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// One `access_client` row as stored.
struct AccessClientRow: Sendable, SQLRowDecodable {
    /// The stored key, which readers never trust: the key is recomputed from the code.
    let key: [UInt8]
    /// The code's JSON.
    let code: String
    /// The host kind.
    let kind: String
    /// The display name.
    let displayName: String
    /// The icon path.
    let iconPath: String?
    /// The decision code.
    let state: Int64
    /// The generation.
    let generation: Int64

    /// Decodes `client_key, code, host_kind, display_name, icon_path, state, generation`.
    init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        key = try cursor.blob(0)
        code = try cursor.text(1)
        kind = try cursor.text(2)
        displayName = try cursor.text(3)
        iconPath = try cursor.optionalText(4)
        state = try cursor.int64(5)
        generation = try cursor.int64(6)
    }
}

/// Reads of `access_client`.
enum AccessClientQuery: StoreQuery {
    /// Every row.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = AccessClientRow

    /// The SQL.
    var sql: StaticString {
        "SELECT client_key, code, host_kind, display_name, icon_path, state, generation FROM access_client ORDER BY client_key"
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Writes of `access_client`.
enum AccessClientStatement: StoreStatement {
    /// Inserts or replaces one client's row.
    case upsert

    /// Key, code, host kind, display name, icon path, state, generation.
    typealias Bindings = Parameters<[UInt8], String, String, String, String?, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO access_client (client_key, code, host_kind, display_name, icon_path, state, generation) VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (client_key) DO UPDATE SET code = excluded.code, host_kind = excluded.host_kind, display_name = excluded.display_name,
        icon_path = excluded.icon_path, state = excluded.state, generation = excluded.generation
        """
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Deletes of one client's rows.
enum AccessClientDelete: StoreStatement {
    /// The client's row.
    case client
    /// Its grants.
    case grants

    /// The client key.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .client: "DELETE FROM access_client WHERE client_key = ?"
        case .grants: "DELETE FROM access_grant WHERE client_key = ?"
        }
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Deletes every row of the module but the generation (Forget All Apps).
enum AccessModuleClear: StoreStatement {
    /// The clients.
    case clients
    /// The grants.
    case grants

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .clients: "DELETE FROM access_client"
        case .grants: "DELETE FROM access_grant"
        }
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// One `access_grant` row as stored.
struct AccessGrantStoredRow: Sendable, SQLRowDecodable {
    /// The row, when its keys decode.
    let row: StoredGrantRow?

    /// Decodes `client_key, account_key, generation, body`.
    init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        let client = try cursor.blob(0)
        let account = try cursor.blob(1)
        let generation = try cursor.int64(2)
        let body = try cursor.blob(3)
        guard let clientKey = try? ClientKey(bytes: client), let accountKey = try? AccountKey(String(decoding: account, as: UTF8.self)) else {
            row = nil
            return
        }
        row = StoredGrantRow(client: clientKey, account: accountKey, generation: generation, body: body)
    }
}

/// Reads of `access_grant`.
enum AccessGrantQuery: StoreQuery {
    /// Every row.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = AccessGrantStoredRow

    /// The SQL.
    var sql: StaticString { "SELECT client_key, account_key, generation, body FROM access_grant ORDER BY client_key, account_key" }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Whether any grant row names an account (the arrival journal's switch, 8.2).
enum AccessGrantPresenceQuery: StoreQuery {
    /// The count of one account's rows.
    case rows

    /// The account key's bytes.
    typealias Bindings = [UInt8]
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM access_grant WHERE account_key = ?" }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Writes of `access_grant`.
enum AccessGrantStatement: StoreStatement {
    /// Inserts or replaces one grant.
    case upsert

    /// Client, account, generation, sealed body.
    typealias Bindings = Parameters<[UInt8], [UInt8], Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO access_grant (client_key, account_key, generation, body) VALUES (?, ?, ?, ?)
        ON CONFLICT (client_key, account_key) DO UPDATE SET generation = excluded.generation, body = excluded.body
        """
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Deletes one grant.
enum AccessGrantDelete: StoreStatement {
    /// The grant of one client on one account.
    case one

    /// Client, account.
    typealias Bindings = Parameters<[UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString { "DELETE FROM access_grant WHERE client_key = ? AND account_key = ?" }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// One `access_control` row as stored, with one of its MACs (a row per MAC, or one with none).
struct AccessControlStoredRow: Sendable, SQLRowDecodable {
    /// The request id.
    let id: [UInt8]
    /// The kind code.
    let kind: Int64
    /// The generation.
    let generation: Int64
    /// The step (kind 1).
    let step: [UInt8]?
    /// The answer (kind 1).
    let answer: Int64?
    /// The agent file (kinds 2, 3 and 4).
    let file: [UInt8]?
    /// The bound (kind 2).
    let beforeSeq: Int64?
    /// The client (kind 4).
    let client: [UInt8]?
    /// One MAC's account, when the row has MACs.
    let account: [UInt8]?
    /// That MAC.
    let mac: [UInt8]?

    /// Decodes `request_id, kind, generation, step_id, answer, agent_file, before_seq, client_key, account_key, mac`.
    init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        id = try cursor.blob(0)
        kind = try cursor.int64(1)
        generation = try cursor.int64(2)
        step = try cursor.optionalBlob(3)
        answer = try cursor.optionalInt64(4)
        file = try cursor.optionalBlob(5)
        beforeSeq = try cursor.optionalInt64(6)
        client = try cursor.optionalBlob(7)
        account = try cursor.optionalBlob(8)
        mac = try cursor.optionalBlob(9)
    }
}

/// The rows answering one step, with their MACs, newest first.
enum AccessControlAnswerQuery: StoreQuery {
    /// The query.
    case byStep

    /// The step id.
    typealias Bindings = [UInt8]
    /// One row per MAC.
    typealias Row = AccessControlStoredRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT c.request_id, c.kind, c.generation, c.step_id, c.answer, c.agent_file, c.before_seq, c.client_key, m.account_key, m.mac
        FROM access_control c LEFT JOIN access_control_mac m ON m.request_id = c.request_id
        WHERE c.kind = 1 AND c.step_id = ? ORDER BY c.rowid DESC
        """
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Every clear and forget request with its MACs, oldest first.
enum AccessControlRequestQuery: StoreQuery {
    /// The query.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One row per MAC.
    typealias Row = AccessControlStoredRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT c.request_id, c.kind, c.generation, c.step_id, c.answer, c.agent_file, c.before_seq, c.client_key, m.account_key, m.mac
        FROM access_control c LEFT JOIN access_control_mac m ON m.request_id = c.request_id
        WHERE c.kind <> 1 ORDER BY c.rowid
        """
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Writes of `access_control`.
enum AccessControlStatement: StoreStatement {
    /// Inserts one control row.
    case insert

    /// Request id, kind, generation, step, answer, agent file, bound, client.
    typealias Bindings = Parameters<[UInt8], Int64, Int64, [UInt8]?, Int64?, [UInt8]?, Int64?, [UInt8]?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO access_control (request_id, kind, generation, step_id, answer, agent_file, before_seq, client_key)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Writes of `access_control_mac`.
enum AccessControlMACStatement: StoreStatement {
    /// Inserts one MAC.
    case insert

    /// Request id, account, MAC.
    typealias Bindings = Parameters<[UInt8], [UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT INTO access_control_mac (request_id, account_key, mac) VALUES (?, ?, ?)" }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Keeps the control rows bounded: the newest step answers and only the newest request of each other kind.
enum AccessControlTrim: StoreStatement {
    /// Deletes all but the newest `?` step answers.
    case stepAnswers
    /// Deletes every request of one kind (before the newest is written).
    case requestsOfKind

    /// `stepAnswers`: the count kept; `requestsOfKind`: the kind.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .stepAnswers:
            "DELETE FROM access_control WHERE kind = 1 AND rowid NOT IN (SELECT rowid FROM access_control WHERE kind = 1 ORDER BY rowid DESC LIMIT ?)"
        case .requestsOfKind:
            "DELETE FROM access_control WHERE kind = ?"
        }
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// Keeps the `forget_client` requests bounded: one per client, and only the newest `AgentAccessRegistry.retainedForgets`.
enum AccessControlForgetTrim: StoreStatement {
    /// Deletes the `forget_client` request of one client (before its newest is written).
    case ofClient
    /// Deletes all but the newest `?` `forget_client` requests.
    case keepNewest

    /// `ofClient`: the client's key; `keepNewest`: the count kept.
    typealias Bindings = AccessControlForgetTrimBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .ofClient:
            "DELETE FROM access_control WHERE kind = 4 AND client_key = ?"
        case .keepNewest:
            "DELETE FROM access_control WHERE kind = 4 AND rowid NOT IN (SELECT rowid FROM access_control WHERE kind = 4 ORDER BY rowid DESC LIMIT ?)"
        }
    }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}

/// The bindings of `AccessControlForgetTrim`.
enum AccessControlForgetTrimBindings: SQLBindable {
    /// A client's key.
    case client([UInt8])
    /// A count.
    case count(Int64)

    /// Binds the value.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .client(let key): try key.bind(to: &cursor)
        case .count(let count): try count.bind(to: &cursor)
        }
    }
}

/// Deletes the MACs whose control row is gone.
enum AccessControlOrphans: StoreStatement {
    /// The delete.
    case macs

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM access_control_mac WHERE request_id NOT IN (SELECT request_id FROM access_control)" }
    /// `agent_access`.
    var module: SchemaModuleID { .agentAccess }
}
