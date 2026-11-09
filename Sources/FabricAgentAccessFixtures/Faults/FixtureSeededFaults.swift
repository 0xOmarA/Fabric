package import FabricAgentAccess
internal import FabricMCP

/// The fixtures' part of 17.5's seeded faults (agent access 17.5; W12.7i, W12.7s to W12.7y add theirs): a fault a test
/// host switches on with `--seeded-fault`, so each generic test is shown failing on the mistake it claims to catch. A
/// fault lives only here and in the test host; nothing the agent or the app links can switch one on.
package enum FixtureFault: Sendable, Hashable, CaseIterable {
    /// AA-G17's untrusted text in an error: `fixture_whoami` answers the display name it read in its error's text
    /// (`FixtureWhoamiNamingInError`).
    case untrustedTextInError
}

extension FixtureCatalog {
    /// `entries` (production's and the fixtures', as the host serves them) with `fault` switched on: the entry it
    /// changes replaced by its faulty twin, in the same place, every other entry as it is.
    package static func seeding(_ fault: FixtureFault, into entries: [AccessCatalogEntry]) -> [AccessCatalogEntry] {
        switch fault {
        case .untrustedTextInError:
            entries.map { entry in
                guard case .tool(let tool) = entry, tool.descriptor.name == FixtureWhoami.name else {
                    return entry
                }
                return .tool(FixtureWhoamiNamingInError.self)
            }
        }
    }
}
