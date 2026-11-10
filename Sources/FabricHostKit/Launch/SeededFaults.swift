internal import FabricAgentAccess
internal import FabricAgentAccessFixtures
internal import FabricCore
internal import FabricRuntime
internal import FabricStore

/// `--seeded-fault <name>` (agent access 17.5): a fault a generic test claims to catch, switched on in a test host so the
/// test can be shown failing on it. Each case is a switch in the fixtures (`FixtureSeededFault`), in an agent-access
/// host or in an app host's writer; nothing in the agent or the app carries one, no shipping executable parses the
/// option, and a host without it serves exactly what it would otherwise. W12.7t to W12.7y add their cases here.
///
/// | Name | Generic test | Where it acts | What goes wrong |
/// |------|--------------|---------------|-----------------|
/// | `schema-mismatch` | AA-G2 | fixtures | `fixture_device_preference` answers a value its output schema does not allow |
/// | `wrong-annotation` | AA-G4 | fixtures | `fixture_step` is listed idempotent while each call adds a message |
/// | `unenforced-scope` | AA-G5 | app host | `approveAgentClient` writes every grant at Read and Send whatever scope it names |
/// | `missing-audit-row` | AA-G7 | agent-access host | a call that succeeded leaves no row in `access_activity` |
/// | `leaked-token` | AA-G18 | fixtures | `fixture_numbers`' page cursor opens for any client and is not sealed |
/// | `untrusted-text-in-error` | AA-G17 | fixtures | `fixture_whoami` answers the display name it read in its error's text |
///
/// A host refuses a fault it cannot serve, so a test cannot think it seeded a fault the host never served: a fixtures'
/// fault needs `--agent-access fixtures`, an agent-access host's fault `--agent-access on` or `fixtures`, and an app
/// host's fault `--host-role app` (with or without agent access, as the app runs in production).
enum SeededFault: String, Sendable, Equatable, CaseIterable {
    /// AA-G2's: a structured result that breaks its tool's output schema.
    case schemaMismatch = "schema-mismatch"
    /// AA-G4 `annotationsTellTheTruth`'s: `fixture_step` declared as reaching a state, so its listed hints call it
    /// idempotent while each call asks in Fabric and adds a message.
    case wrongAnnotation = "wrong-annotation"
    /// AA-G5 `scopeIsEnforcedInEveryLayer`'s: an app host's `approveAgentClient` writes every grant at Read and Send, with
    /// the classes Read and Send admits, whatever scope the line names, so a client the user approved Read Only lists
    /// and runs the send tools.
    case unenforcedScope = "unenforced-scope"
    /// AA-G7's: a successful call with no activity row.
    case missingAuditRow = "missing-audit-row"
    /// AA-G18's: a token another client can use.
    case leakedToken = "leaked-token"
    /// AA-G17's: untrusted text in Fabric's own sentence, an error's.
    case untrustedTextInError = "untrusted-text-in-error"

    /// Where a fault's mistake lives, which says which host can serve it.
    enum Site: Equatable {
        /// A fixture's faulty variant, served by an agent-access host serving the fixtures.
        case fixture(FixtureSeededFault)
        /// The agent-access host's own composition, under either catalog.
        case agentAccessHost
        /// The app host's grant writer.
        case appHost
    }

    /// Where this fault acts.
    var site: Site {
        switch self {
        case .schemaMismatch: .fixture(.schemaMismatch)
        case .wrongAnnotation: .fixture(.wrongAnnotation)
        case .leakedToken: .fixture(.leakedToken)
        case .untrustedTextInError: .fixture(.untrustedTextInError)
        case .missingAuditRow: .agentAccessHost
        case .unenforcedScope: .appHost
        }
    }

    /// The fault `--seeded-fault` names, `nil` without the option; refused when a host of `role` with `access` cannot
    /// serve it.
    init?(parsing text: String?, role: HostRole, access: HostAgentAccess) throws(HostOptionError) {
        guard let text else {
            return nil
        }
        guard let fault = SeededFault(rawValue: text) else {
            throw .malformed("--seeded-fault", text)
        }
        switch (fault.site, access, role) {
        case (.appHost, _, .app), (.agentAccessHost, .on, _), (.fixture, .on(_, _, .withFixtures), _):
            self = fault
        case (.appHost, _, .agent):
            throw .malformed("--seeded-fault", "\(text) needs --host-role app")
        case (.agentAccessHost, .off, _), (.fixture, .off, _):
            throw .malformed("--seeded-fault", "needs --agent-access on or fixtures")
        case (.fixture, .on(_, _, .production), _):
            throw .malformed("--seeded-fault", "\(text) needs --agent-access fixtures")
        }
    }

    /// The fixtures' switch this fault is, `nil` for a fault of a host's own.
    var fixtureFault: FixtureSeededFault? {
        guard case .fixture(let fault) = site else {
            return nil
        }
        return fault
    }

    /// The entries `catalog` serves with `fault` seeded: the fixtures' faulty variant in place of the fixture it stands
    /// for, or the catalog's own entries for a host fault and for no fault.
    static func entries(of catalog: HostAccessCatalog, seeding fault: SeededFault?) -> [AccessCatalogEntry] {
        guard let fixture = fault?.fixtureFault, catalog == .withFixtures else {
            return catalog.entries
        }
        return AccessCatalog.productionEntries + FixtureCatalog.entries(seeding: fixture)
    }

    /// The scope an app host's writer records when the user chose `scope`, under `fault`.
    static func written(_ scope: AccessScope, under fault: SeededFault?) -> AccessScope {
        fault == .unenforcedScope ? .readAndSend : scope
    }

    /// Seeds the host's own part of `fault` into `paths` before the server composes: for `missing-audit-row`, a trigger
    /// on `agent.sqlite`'s `access_activity` that drops every row of a call that succeeded (`succeeded`, or a read's
    /// `counted`) before it lands, written through a connection of its own as any other process could. The agent's
    /// recorder sees no error, as with a recorder that skipped the write; refusals, failures and approval events are
    /// still written. Nothing for the other faults or no fault.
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
