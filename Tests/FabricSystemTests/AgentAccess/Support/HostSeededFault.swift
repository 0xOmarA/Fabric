/// A fault the agent host's `--seeded-fault` switches on (agent access 17.5): its option value, so a generic test is
/// shown failing on the fault it claims to catch (`ServedCatalog.withFixturesSeeding`). The host's `SeededFault` says
/// what each one breaks.
enum HostSeededFault: String, Sendable, CaseIterable {
    /// AA-G2's: `fixture_device_preference` answers a value its listed output schema does not allow.
    case schemaMismatch = "schema-mismatch"
    /// AA-G7's: a call that succeeded leaves no activity row.
    case missingAuditRow = "missing-audit-row"
    /// AA-G18's: `fixture_numbers`' page cursor opens for any client.
    case leakedToken = "leaked-token"
    /// AA-G17's: `fixture_whoami` answers the display name it read in its error's text.
    case untrustedTextInError = "untrusted-text-in-error"
}
