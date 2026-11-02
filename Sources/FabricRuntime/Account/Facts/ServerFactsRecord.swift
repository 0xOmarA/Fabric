package import FabricAPI
package import FabricAccount
package import FabricCore
internal import FabricJSON
package import FabricNet
package import FabricStore

/// The account's persisted server facts as one value (ES 1.2.5): never recorded, or the document the last refresh
/// that changed something wrote.
package enum StoredServerFacts: Sendable, Equatable {
    /// No refresh has recorded anything in this store yet.
    case neverRecorded
    /// The facts as last recorded.
    case recorded(ServerFacts)

    /// The four facts, every one unknown when nothing was recorded.
    package var values: ServerFactValues {
        switch self {
        case .neverRecorded: .neverFetched
        case .recorded(let facts): ServerFactValues(facts)
        }
    }

    /// The `/capabilities` answer, unknown when nothing was recorded; readers outside FabricNet's dependants (the
    /// settings' `m.get_login_token` gate in FabricUI) read it here.
    package var capabilities: Knowledge<ServerCapabilities> {
        values.capabilities
    }

    /// The media endpoints the facts imply (C92): unknown until `/versions` is known.
    package var mediaEndpointGeneration: MediaEndpointGeneration {
        switch self {
        case .neverRecorded: .unknown
        case .recorded(let facts): facts.mediaEndpointGeneration
        }
    }

    /// The media endpoints of an account of `access` (ES 1.2.7): a guest's authenticated reads only from v1.12.
    package func mediaEndpointGeneration(for access: AccountAccess) -> MediaEndpointGeneration {
        switch self {
        case .neverRecorded: .unknown
        case .recorded(let facts): facts.mediaEndpointGeneration(for: access.tokenAccess)
        }
    }
}

/// Reads and writes the `edge` module's `server_facts` row (ES 1.2.5): readers in any process read it from a snapshot,
/// the owner's `ServerFactsLoop` writes it, marking `serverFacts` so the window's media repository follows the change.
///
/// ```swift
/// let stored = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
/// repository.useEndpointGeneration(stored.mediaEndpointGeneration)
/// ```
package enum ServerFactsRecord {
    /// The facts as a snapshot holds them.
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> StoredServerFacts {
        try decode(try snapshot.query(ServerFactsQuery.document, NoBindings()).first)
    }

    /// The facts as the writer's transaction holds them.
    package static func read(in txn: borrowing WriteTransaction) throws(StoreFailure) -> StoredServerFacts {
        try decode(try txn.query(ServerFactsQuery.document, NoBindings()).first)
    }

    /// Replaces the row with `facts`, marking `serverFacts` at account scope.
    package static func record(_ facts: ServerFacts, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(ServerFactsWrite.upsert, facts.jsonValue().encoded(), effect: .changes([.serverFacts: [.account]]))
    }

    /// The value of a row, or `neverRecorded` without one; a document this build cannot decode is a corrupt row.
    private static func decode(_ document: [UInt8]?) throws(StoreFailure) -> StoredServerFacts {
        guard let document else {
            return .neverRecorded
        }
        do {
            return .recorded(try ServerFacts(json: try JSONDocument.parse(document).root))
        } catch {
            throw .corruptRow(RowLocation(module: .edge, column: "server_facts.document", defect: .undecodableJSON))
        }
    }
}

/// The facts document.
enum ServerFactsQuery: StoreQuery {
    /// The one row's document.
    case document

    /// No parameters.
    typealias Bindings = NoBindings
    /// The JSON bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT document FROM server_facts WHERE singleton = 1" }
    /// `edge`.
    var module: SchemaModuleID { .edge }
}

/// Writes the facts document.
enum ServerFactsWrite: StoreStatement {
    /// Inserts the row or replaces its document.
    case upsert

    /// The JSON bytes.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO server_facts (singleton, document) VALUES (1, ?1) ON CONFLICT (singleton) DO UPDATE SET document = excluded.document"
    }
    /// `edge`.
    var module: SchemaModuleID { .edge }
}
