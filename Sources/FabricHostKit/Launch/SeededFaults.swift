internal import FabricAgentAccess
internal import FabricAgentAccessFixtures

/// `--seeded-fault <name>` (agent access 17.5): a fault a generic test is shown to catch, seeded into a test host only.
/// Each case is one fault and the switch that seeds it; the host serves the catalog the fault names in place of the
/// one `--agent-access` names, and every fault here needs `--agent-access fixtures`, since each lives in the fixtures.
/// A package that proves another generic test adds its case here and never edits `HostOptions.swift`.
///
/// ```
/// FabricHost --host-role agent ... --agent-access fixtures --access-port any --seeded-fault untrusted-text-in-error
/// ```
enum SeededFault: String, Sendable, Equatable, CaseIterable {
    /// AA-G17's: `fixture_whoami` answers the display name it read in its error's text
    /// (`FixtureCatalog.entriesWithUntrustedTextInError`).
    case untrustedTextInError = "untrusted-text-in-error"

    /// The fault `text` names, for a host serving `access`: a name no case has, or a fault without the fixture
    /// catalog, is refused.
    init(parsing text: String, access: HostAgentAccess) throws(HostOptionError) {
        guard let fault = SeededFault(rawValue: text) else {
            throw .malformed("--seeded-fault", text)
        }
        guard case .on(_, _, .withFixtures) = access else {
            throw .malformed("--seeded-fault", "needs --agent-access fixtures")
        }
        self = fault
    }

    /// The catalog entries a host composes with this fault seeded.
    var entries: [AccessCatalogEntry] {
        switch self {
        case .untrustedTextInError: AccessCatalog.productionEntries + FixtureCatalog.entriesWithUntrustedTextInError
        }
    }
}
