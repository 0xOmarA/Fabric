internal import FabricAgentAccess
internal import FabricAgentAccessFixtures
internal import FabricCore
internal import FabricRuntime
internal import FabricStore

/// `--seeded-fault <name>` (agent access 17.5): a fault a generic test claims to catch, switched on in an agent-access
/// test host so the test can be shown failing on it. Each case is a switch in the fixtures (`FixtureSeededFault`) or in
/// this host; nothing in the agent or the app carries one, and a host without the option serves exactly what it would
/// otherwise.
///
/// | Name | Generic test | What goes wrong |
/// |------|--------------|-----------------|
/// | `schema-mismatch` | AA-G2 | `fixture_device_preference` answers a value its output schema does not allow |
/// | `missing-audit-row` | AA-G7 | a call that succeeded leaves no row in `access_activity` |
/// | `leaked-token` | AA-G18 | `fixture_numbers`' page cursor opens for any client and is not sealed |
/// | `untrusted-text-in-error` | AA-G17 | `fixture_whoami` answers the display name it read in its error's text |
///
/// The fixtures' faults need `--agent-access fixtures`, and every fault needs agent access on; the host refuses the
/// option otherwise, so a test cannot think it seeded a fault the host never served.
enum SeededFault: String, Sendable, Equatable, CaseIterable {
    /// AA-G2's: a structured result that breaks its tool's output schema.
    case schemaMismatch = "schema-mismatch"
    /// AA-G7's: a successful call with no activity row.
    case missingAuditRow = "missing-audit-row"
    /// AA-G18's: a token another client can use.
    case leakedToken = "leaked-token"
    /// AA-G17's: untrusted text in Fabric's own sentence, an error's.
    case untrustedTextInError = "untrusted-text-in-error"

    /// The fault `--seeded-fault` names, `nil` without the option; refused when `access` cannot serve it.
    init?(parsing text: String?, access: HostAgentAccess) throws(HostOptionError) {
        guard let text else {
            return nil
        }
        guard let fault = SeededFault(rawValue: text) else {
            throw .malformed("--seeded-fault", text)
        }
        switch (access, fault.fixtureFault) {
        case (.off, _):
            throw .malformed("--seeded-fault", "needs --agent-access on or fixtures")
        case (.on(_, _, .production), .some):
            throw .malformed("--seeded-fault", "\(text) needs --agent-access fixtures")
        case (.on, _):
            self = fault
        }
    }

    /// The fixtures' switch this fault is, `nil` for a fault of the host's own.
    var fixtureFault: FixtureSeededFault? {
        switch self {
        case .schemaMismatch: .schemaMismatch
        case .leakedToken: .leakedToken
        case .untrustedTextInError: .untrustedTextInError
        case .missingAuditRow: nil
        }
    }

    /// The entries `catalog` serves with `fault` seeded: the fixtures' faulty variant in place of the fixture it stands
    /// for, or the catalog's own entries for a host fault and for no fault.
    static func entries(of catalog: HostAccessCatalog, seeding fault: SeededFault?) -> [AccessCatalogEntry] {
        guard let fixture = fault?.fixtureFault, catalog == .withFixtures else {
            return catalog.entries
        }
        return AccessCatalog.productionEntries + FixtureCatalog.entries(seeding: fixture)
    }

    /// Seeds the host's own part of `fault` into `paths` before the server composes: for `missing-audit-row`, a trigger
    /// on `agent.sqlite`'s `access_activity` that drops every row of a call that succeeded (`succeeded`, or a read's
    /// `counted`) before it lands, written through a connection of its own as any other process could. The agent's
    /// recorder sees no error, as with a recorder that skipped the write; refusals, failures and approval events are
    /// still written. Nothing for the fixtures' faults or no fault.
    static func seed(_ fault: SeededFault?, into paths: FabricPaths, profile: ConnectionProfile) async throws(StoreFailure) {
        guard fault == .missingAuditRow else {
            return
        }
        let database: SharedDatabase
        switch try await SharedDatabase.open(paths.agentStore, kind: .agentStatus, modules: try Self.agentModules(), profile: profile) {
        case .opened(let opened), .recreated(let opened, _):
            database = opened
        }
        try await database.write { txn throws(StoreFailure) in
            try txn.execute(SeededAuditTrigger.dropSuccessfulCalls, NoBindings())
        }
    }

    /// `agent.sqlite`'s module set.
    private static func agentModules() throws(StoreFailure) -> SchemaModuleSet {
        do {
            return try SchemaModuleSet.agentStatus
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "agent module set: \(error)"))
        }
    }
}

/// The trigger of `--seeded-fault missing-audit-row` (agent access 11, 17.5): every insert into `access_activity` of a
/// row whose outcome is `succeeded` or `counted` is abandoned (`RAISE(IGNORE)`), so the statement writes nothing and
/// raises no error.
private enum SeededAuditTrigger: StoreStatement {
    /// Creates the trigger.
    case dropSuccessfulCalls

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        CREATE TRIGGER IF NOT EXISTS seeded_missing_audit_row BEFORE INSERT ON access_activity \
        WHEN NEW.outcome IN ('succeeded', 'counted') BEGIN SELECT RAISE(IGNORE); END
        """
    }

    /// `agent.sqlite`'s module.
    var module: SchemaModuleID { .agentStatus }
}
