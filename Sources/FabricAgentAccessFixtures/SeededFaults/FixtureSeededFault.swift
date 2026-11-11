package import FabricAgentAccess

/// The fixtures' seeded faults (agent access 17.5): each a faulty variant of one fixture tool, served in its place under
/// the test host's `--seeded-fault`, so a generic test can be shown failing on the fault it claims to catch. A variant
/// keeps its fixture's wire name, so the fixture's registered `ToolCase` runs against it with no other change.
package enum FixtureSeededFault: Sendable, Hashable, CaseIterable {
    /// AA-G2's: `fixture_device_preference` answers a value its listed output schema does not allow
    /// (`MismatchedDevicePreference`).
    case schemaMismatch
    /// AA-G4's: `fixture_step` declared as reaching a state, so the listing calls it idempotent, while each call still
    /// asks in Fabric and adds a message (`MisannotatedFixtureStep`).
    case wrongAnnotation
    /// AA-G18's: `fixture_numbers`' page cursor is plain text bound to no client (`LeakedTokenNumbers`).
    case leakedToken
    /// AA-G17's: `fixture_whoami` answers the display name it read in its error's text (`FixtureWhoamiNamingInError`).
    case untrustedTextInError
}

extension FixtureCatalog {
    /// The fixture entries with `fault`'s variant in place of the fixture of the same wire name, in the same position.
    package static func entries(seeding fault: FixtureSeededFault) -> [AccessCatalogEntry] {
        let variant: AccessCatalogEntry =
            switch fault {
            case .schemaMismatch: .tool(MismatchedDevicePreference.self)
            case .wrongAnnotation: .tool(MisannotatedFixtureStep.self)
            case .leakedToken: .tool(LeakedTokenNumbers.self)
            case .untrustedTextInError: .tool(FixtureWhoamiNamingInError.self)
            }
        guard case .tool(let replacing) = variant else {
            return entries
        }
        return entries.map { entry in
            guard case .tool(let tool) = entry, tool.descriptor.name == replacing.descriptor.name else {
                return entry
            }
            return variant
        }
    }
}
