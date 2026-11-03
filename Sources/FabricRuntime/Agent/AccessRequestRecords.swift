internal import FabricAccount
package import FabricCore
internal import FabricJSON
package import FabricStore

/// The `access_request` rows of `agent.sqlite` (agent access 4.3, 4.4, 12.2): one row per unapproved client that called,
/// written only by the agent with one MAC per registered account, read by the app's `AccessRequestReader`.
///
/// At most 64 rows: a write past the bound evicts the least recently seen rows first. "Seen" is an order bumped when
/// the agent refreshes a row (at most once per 10 minutes per client, decided in memory on the injected clock), never a
/// time (Law 14).
///
/// ```swift
/// try await store.recordAccessRequest(fields, macs: fields.macs(under: keys))
/// let rows = try await store.accessRequests()
/// ```
extension AgentStatusStore {
    /// The most request rows kept (12.2).
    package static let maximumAccessRequests = 64

    /// Writes `fields` with `macs` as the client's row (replacing its earlier row and MACs), marks it the most recently
    /// seen and evicts past the bound, in one transaction.
    package func recordAccessRequest(_ fields: AccessRequestFields, macs: [AccountKey: AccessMAC]) async throws(StoreFailure) {
        let row = AccessRequestBinding(fields)
        try await database.write { txn throws(StoreFailure) in
            try Self.write(&txn, row, macs: macs)
            try txn.execute(AccessRequestTrim.keepNewest, Int64(Self.maximumAccessRequests))
            try txn.execute(AccessRequestMACTrim.orphans, NoBindings())
        }
    }

    /// Marks `client`'s row the most recently seen; answers whether a row exists.
    package func touchAccessRequest(_ client: ClientKey) async throws(StoreFailure) -> Bool {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(AccessRequestTouch.seen, client.bytes)
            return try txn.changes() == 1
        }
    }

    /// Every request row with its MACs, the most recently seen first; a row this build cannot decode is left out.
    package func accessRequests() async throws(StoreFailure) -> [StoredAccessRequest] {
        let rows = try await database.read { txn throws(StoreFailure) in
            try txn.query(AccessRequestQuery.all, NoBindings())
        }
        var order: [[UInt8]] = []
        var fields: [[UInt8]: AccessRequestFields] = [:]
        var macs: [[UInt8]: [AccountKey: AccessMAC]] = [:]
        for row in rows {
            if fields[row.client] == nil {
                guard let decoded = row.fields else {
                    continue
                }
                order.append(row.client)
                fields[row.client] = decoded
            }
            if let account = row.account.flatMap({ try? AccountKey(String(decoding: $0, as: UTF8.self)) }), let mac = row.mac.flatMap({ try? AccessMAC(bytes: $0) }) {
                macs[row.client, default: [:]][account] = mac
            }
        }
        return order.compactMap { client in
            fields[client].map { StoredAccessRequest(fields: $0, macs: macs[client] ?? [:]) }
        }
    }

    /// Replaces every request row with `rows` in one transaction (an account was added: the resigned rows of
    /// `AccessRequestReader.resigned`, every other row deleted, 4.3), keeping their seen order.
    package func replaceAccessRequests(with rows: [StoredAccessRequest]) async throws(StoreFailure) {
        let bindings = rows.reversed().map { (AccessRequestBinding($0.fields), $0.macs) }
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(AccessRequestClear.rows, NoBindings())
            try txn.execute(AccessRequestClear.macs, NoBindings())
            for (row, macs) in bindings {
                try Self.write(&txn, row, macs: macs)
            }
        }
    }

    /// Deletes `client`'s request row (approved, denied or removed).
    package func deleteAccessRequest(_ client: ClientKey) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(AccessRequestDelete.row, client.bytes)
            try txn.execute(AccessRequestMACTrim.orphans, NoBindings())
        }
    }

    /// Writes one row and its MACs inside `txn`.
    private static func write(_ txn: inout DatabaseTransaction, _ row: AccessRequestBinding, macs: [AccountKey: AccessMAC]) throws(StoreFailure) {
        try txn.execute(AccessRequestDelete.row, row.client)
        try txn.execute(
            AccessRequestInsert.row,
            Parameters(row.client, row.code, row.kind, row.displayName, row.teamName, row.iconPath, row.declaredName, row.requestCode, row.activation))
        for (account, mac) in macs {
            try txn.execute(AccessRequestMACInsert.row, Parameters(row.client, Array(account.rawValue.utf8), mac.bytes))
        }
    }
}

/// One request's columns.
private struct AccessRequestBinding: Sendable {
    /// The client key.
    let client: [UInt8]
    /// The code's canonical JSON.
    let code: String
    /// The host kind.
    let kind: String
    /// The display name.
    let displayName: String
    /// The team name.
    let teamName: String?
    /// The icon path.
    let iconPath: String?
    /// The declared name.
    let declaredName: String?
    /// The request code.
    let requestCode: String
    /// The activation token's hash.
    let activation: [UInt8]

    /// The columns of `fields`.
    init(_ fields: AccessRequestFields) {
        client = fields.identity.key.bytes
        let encoded = (try? CanonicalJSON.encode(fields.identity.code.jsonValue())) ?? fields.identity.code.jsonValue().encoded()
        code = String(decoding: encoded, as: UTF8.self)
        kind = fields.identity.kind.rawValue
        displayName = fields.identity.displayName
        teamName = fields.teamName
        iconPath = fields.identity.iconPath
        declaredName = fields.declaredName
        requestCode = fields.code.text
        activation = fields.activationHash
    }
}

/// One request row joined with one of its MACs.
struct AccessRequestStoredRow: Sendable, SQLRowDecodable {
    /// The stored client key.
    let client: [UInt8]
    /// The fields, when they decode and the code's key is the stored one.
    let fields: AccessRequestFields?
    /// One MAC's account.
    let account: [UInt8]?
    /// That MAC.
    let mac: [UInt8]?

    /// Decodes `client_key, code, host_kind, display_name, team_name, icon_path, declared_name, request_code, activation,
    /// account_key, mac`.
    init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        client = try cursor.blob(0)
        let codeText = try cursor.text(1)
        let kind = try cursor.text(2)
        let displayName = try cursor.text(3)
        let teamName = try cursor.optionalText(4)
        let iconPath = try cursor.optionalText(5)
        let declaredName = try cursor.optionalText(6)
        let requestCode = try cursor.text(7)
        let activation = try cursor.blob(8)
        account = try cursor.optionalBlob(9)
        mac = try cursor.optionalBlob(10)
        guard let document = try? JSONDocument.parse(Array(codeText.utf8)), let code = try? ClientCode(json: document.root),
            let hostKind = ClientHostKind(rawValue: kind), let parsedCode = RequestCode(requestCode), activation.count == 32
        else {
            fields = nil
            return
        }
        fields = AccessRequestFields(
            identity: ClientIdentity(code: code, kind: hostKind, displayName: displayName, iconPath: iconPath), teamName: teamName,
            declaredName: declaredName, code: parsedCode, activationHash: activation)
    }
}

/// Every request row with its MACs, the most recently seen first.
enum AccessRequestQuery: StoreQuery {
    /// The query.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One row per MAC.
    typealias Row = AccessRequestStoredRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.client_key, r.code, r.host_kind, r.display_name, r.team_name, r.icon_path, r.declared_name, r.request_code, r.activation,
        m.account_key, m.mac FROM access_request r LEFT JOIN access_request_mac m ON m.client_key = r.client_key ORDER BY r.seen_order DESC
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Inserts one request row as the most recently seen.
enum AccessRequestInsert: StoreStatement {
    /// The insert.
    case row

    /// Client, code, host kind, display name, team name, icon path, declared name, request code, activation hash.
    typealias Bindings = Parameters<[UInt8], String, String, String, String?, String?, String?, String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO access_request (client_key, code, host_kind, display_name, team_name, icon_path, declared_name, request_code, activation,
        seen_order) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, (SELECT coalesce(max(seen_order), 0) + 1 FROM access_request))
        """
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Inserts one request MAC.
enum AccessRequestMACInsert: StoreStatement {
    /// The insert.
    case row

    /// Client, account, MAC.
    typealias Bindings = Parameters<[UInt8], [UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT INTO access_request_mac (client_key, account_key, mac) VALUES (?, ?, ?)" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Marks one request the most recently seen.
enum AccessRequestTouch: StoreStatement {
    /// The update.
    case seen

    /// The client.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        "UPDATE access_request SET seen_order = (SELECT max(seen_order) + 1 FROM access_request) WHERE client_key = ?"
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Deletes one request row.
enum AccessRequestDelete: StoreStatement {
    /// The row.
    case row

    /// The client.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM access_request WHERE client_key = ?" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Deletes every request row or MAC.
enum AccessRequestClear: StoreStatement {
    /// The rows.
    case rows
    /// The MACs.
    case macs

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .rows: "DELETE FROM access_request"
        case .macs: "DELETE FROM access_request_mac"
        }
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Keeps the most recently seen request rows.
enum AccessRequestTrim: StoreStatement {
    /// Deletes all but the newest `?` rows by seen order.
    case keepNewest

    /// How many are kept.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        "DELETE FROM access_request WHERE client_key NOT IN (SELECT client_key FROM access_request ORDER BY seen_order DESC LIMIT ?)"
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Deletes MACs whose request row is gone.
enum AccessRequestMACTrim: StoreStatement {
    /// The delete.
    case orphans

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM access_request_mac WHERE client_key NOT IN (SELECT client_key FROM access_request)" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}
