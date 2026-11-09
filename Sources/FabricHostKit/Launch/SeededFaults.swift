internal import FabricAgentAccess
internal import FabricAgentAccessFixtures
internal import FabricRuntime

/// `--seeded-fault <name>` (agent access 17.5): one mistake a generic test claims to catch, switched on in a test host,
/// so the test is shown failing on it (W12.7i's option; W12.7s to W12.7y add their cases here and never edit
/// `HostOptions.swift`). Every host a scenario launches gets the same option, and each fault acts only where its
/// mistake would live: an agent host's served catalog, or an app host's writer. No shipping executable parses it.
enum SeededFault: String, Sendable, CaseIterable {
    /// AA-G17 `untrustedTextStaysInDataFields`: an agent host serving the fixtures serves `fixture_whoami` answering the
    /// display name it read in its error's text (`FixtureFault.untrustedTextInError`).
    case untrustedTextInError = "untrusted-text-in-error"

    /// The fault `text` names; any other name is refused with the option's name.
    init(parsing text: String) throws(HostOptionError) {
        guard let fault = SeededFault(rawValue: text) else {
            throw .malformed("--seeded-fault", text)
        }
        self = fault
    }

    /// The catalog entries an agent host serves under `fault`: `entries` with the fault's fixture twin in place.
    static func served(_ entries: [AccessCatalogEntry], under fault: SeededFault?) -> [AccessCatalogEntry] {
        switch fault {
        case .untrustedTextInError: FixtureCatalog.seeding(.untrustedTextInError, into: entries)
        case nil: entries
        }
    }
}
