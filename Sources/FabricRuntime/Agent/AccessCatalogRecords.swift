internal import FabricNotify
package import FabricStore
internal import FabricWork

/// The `access_catalog` rows of `agent.sqlite` (agent access 4.3, CR-W12-109): the catalog summary the running agent
/// publishes at every start, read by the app's sheets and Settings > Agents.
///
/// A publication replaces the whole summary in one transaction, so a reader sees one agent start's summary or the
/// previous one, never a mix. A tool row this build cannot read (an unknown class name from a newer build, a damaged
/// code) is read without the part it cannot read: an unknown class is left out, so the app describes less than the
/// agent offers and the class is not consented to, which withholds its tools (4.2); a damaged header reads as
/// `notPublished`.
///
/// ```swift
/// try await store.publishCatalogSummary(summary)
/// switch try await store.catalogSummary() {
/// case .notPublished: showAgentNotStarted()
/// case .published(let summary): show(summary.sentence(for: scope))
/// }
/// ```
extension AgentStatusStore {
    /// Replaces the summary with `summary` in one transaction.
    package func publishCatalogSummary(_ summary: CatalogSummary) async throws(StoreFailure) {
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(AccessCatalogClear.tools, NoBindings())
            for (position, tool) in summary.tools.enumerated() {
                try txn.execute(
                    AccessCatalogToolStatement.insert,
                    Parameters(
                        Int64(position), tool.name, tool.title, tool.classes.map(\.rawValue).joined(separator: ","), FileIntakeCode(tool.files).rawValue,
                        tool.kind.rawValue))
            }
            try txn.execute(AccessCatalogHeaderStatement.upsert, Parameters(summary.digest.bytes, summary.build.bytes))
        }
    }

    /// The summary the running agent published, or `notPublished` before any agent of this build started.
    package func catalogSummary() async throws(StoreFailure) -> PublishedCatalogSummary {
        let read = try await database.read { txn throws(StoreFailure) in
            CatalogRows(header: try txn.query(AccessCatalogQuery.header, NoBindings()).first, tools: try txn.query(AccessCatalogToolQuery.all, NoBindings()))
        }
        guard let header = read.header, let digest = CatalogDigest(bytes: header.digest) else {
            return .notPublished
        }
        let tools = read.tools.compactMap { row -> CatalogSummaryTool? in
            guard let files = FileIntakeCode(rawValue: row.files), let kind = CatalogToolKind(rawValue: row.kind) else {
                return nil
            }
            let classes = Set(row.classes.split(separator: ",").compactMap { ActionClass(rawValue: String($0)) })
            return CatalogSummaryTool(name: row.name, title: row.title, classes: classes, files: files.intake, kind: kind)
        }
        return .published(CatalogSummary(digest: digest, build: BuildStamp(bytes: header.build), tools: tools))
    }
}

/// The two reads of one summary, taken in one transaction.
private struct CatalogRows: Sendable {
    /// The header row, absent before the first publication.
    let header: AccessCatalogHeaderRow?
    /// The tool rows in listing order.
    let tools: [AccessCatalogToolRow]
}

/// `access_catalog_tool.files` as stored.
private enum FileIntakeCode: Int64 {
    /// The tool takes files.
    case takesFiles = 1
    /// It takes none.
    case noFiles = 2

    /// The code of `intake`.
    init(_ intake: FileIntake) {
        switch intake {
        case .takesFiles: self = .takesFiles
        case .noFiles: self = .noFiles
        }
    }

    /// The intake this code stores.
    var intake: FileIntake {
        switch self {
        case .takesFiles: .takesFiles
        case .noFiles: .noFiles
        }
    }
}

/// The `access_catalog` header as stored.
struct AccessCatalogHeaderRow: Sendable, SQLRowDecodable {
    /// `digest`.
    let digest: [UInt8]
    /// `build_id`.
    let build: [UInt8]

    /// Decodes `digest, build_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        digest = try row.blob(0)
        build = try row.blob(1)
    }
}

/// One `access_catalog_tool` row as stored.
struct AccessCatalogToolRow: Sendable, SQLRowDecodable {
    /// `name`.
    let name: String
    /// `title`.
    let title: String
    /// `classes`.
    let classes: String
    /// `files`.
    let files: Int64
    /// `kind`.
    let kind: Int64

    /// Decodes `name, title, classes, files, kind`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        name = try row.text(0)
        title = try row.text(1)
        classes = try row.text(2)
        files = try row.int64(3)
        kind = try row.int64(4)
    }
}

/// Clears the tool rows before a publication writes its own.
enum AccessCatalogClear: StoreStatement {
    /// Deletes every tool row.
    case tools

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM access_catalog_tool" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Inserts one tool row of the catalog summary.
enum AccessCatalogToolStatement: StoreStatement {
    /// Inserts one row.
    case insert

    /// Position, name, title, classes, files code, kind code.
    typealias Bindings = Parameters<Int64, String, String, String, Int64, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT INTO access_catalog_tool (position, name, title, classes, files, kind) VALUES (?, ?, ?, ?, ?, ?)" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// Writes the catalog summary's header.
enum AccessCatalogHeaderStatement: StoreStatement {
    /// Inserts or replaces the one header row.
    case upsert

    /// Digest, build.
    typealias Bindings = Parameters<[UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO access_catalog (id, digest, build_id) VALUES (1, ?, ?) ON CONFLICT (id) DO UPDATE SET digest = excluded.digest, build_id = excluded.build_id"
    }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The header's read.
enum AccessCatalogQuery: StoreQuery {
    /// The one header row.
    case header

    /// None.
    typealias Bindings = NoBindings
    /// The header.
    typealias Row = AccessCatalogHeaderRow

    /// The SQL.
    var sql: StaticString { "SELECT digest, build_id FROM access_catalog WHERE id = 1" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The tool rows' read.
enum AccessCatalogToolQuery: StoreQuery {
    /// Every tool row in listing order.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One tool row.
    typealias Row = AccessCatalogToolRow

    /// The SQL.
    var sql: StaticString { "SELECT name, title, classes, files, kind FROM access_catalog_tool ORDER BY position" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}
