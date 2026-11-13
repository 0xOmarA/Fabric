internal import FabricAgentAccess
internal import FabricAgentAccessFixtures

/// `--seeded-fault <name>` (agent access 17.5): a fault a generic test claims to catch, switched on in a test host so the
/// test can be shown failing on it. Each case is a switch in the fixtures (`FixtureSeededFault`): a faulty variant of one
/// fixture served in its place; nothing in the agent or the app carries one, no shipping executable parses the option,
/// and a host without it serves exactly what it would otherwise.
///
/// | Name | Generic test | What goes wrong |
/// |------|--------------|-----------------|
/// | `schema-mismatch` | AA-G2 | `fixture_device_preference` answers a value its output schema does not allow |
/// | `wrong-annotation` | AA-G4 | `fixture_step` is listed idempotent while each call adds a message |
/// | `untrusted-text-in-error` | AA-G17 | `fixture_whoami` answers the display name it read in its error's text |
///
/// The rules of the generic tests that the framework enforces for every tool (malformed arguments, scope, audit, tokens,
/// ungranted accounts) are shown failing on their mutations in process, by `CatalogGuaranteeTests` and the framework's
/// own tests, so they need no seeded fault. A host refuses a fault it cannot serve, so a test cannot think it seeded a
/// fault the host never served: every fault needs `--agent-access fixtures`.
enum SeededFault: String, Sendable, Equatable, CaseIterable {
    /// AA-G2's: a structured result that breaks its tool's output schema.
    case schemaMismatch = "schema-mismatch"
    /// AA-G4 `annotationsTellTheTruth`'s: `fixture_step` declared as reaching a state, so its listed hints call it
    /// idempotent while each call asks in Fabric and adds a message.
    case wrongAnnotation = "wrong-annotation"
    /// AA-G17's: untrusted text in Fabric's own sentence, an error's.
    case untrustedTextInError = "untrusted-text-in-error"

    /// The fixtures' switch this fault is.
    var fixtureFault: FixtureSeededFault {
        switch self {
        case .schemaMismatch: .schemaMismatch
        case .wrongAnnotation: .wrongAnnotation
        case .untrustedTextInError: .untrustedTextInError
        }
    }

    /// The fault `--seeded-fault` names, `nil` without the option; refused when a host with `access` cannot serve it.
    init?(parsing text: String?, access: HostAgentAccess) throws(HostOptionError) {
        guard let text else {
            return nil
        }
        guard let fault = SeededFault(rawValue: text) else {
            throw .malformed("--seeded-fault", text)
        }
        switch access {
        case .on(_, _, .withFixtures):
            self = fault
        case .off:
            throw .malformed("--seeded-fault", "needs --agent-access fixtures")
        case .on(_, _, .production):
            throw .malformed("--seeded-fault", "\(text) needs --agent-access fixtures")
        }
    }

    /// The entries `catalog` serves with `fault` seeded: the fixtures' faulty variant in place of the fixture it stands
    /// for, or the catalog's own entries for no fault.
    static func entries(of catalog: HostAccessCatalog, seeding fault: SeededFault?) -> [AccessCatalogEntry] {
        guard let fault, catalog == .withFixtures else {
            return catalog.entries
        }
        return AccessCatalog.productionEntries + FixtureCatalog.entries(seeding: fault.fixtureFault)
    }
}
