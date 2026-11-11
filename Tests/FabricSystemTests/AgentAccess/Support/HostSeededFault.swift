/// One of 17.5's seeded faults, as `FabricHost --seeded-fault` names it (agent access 17.5; the host's `SeededFault` says
/// what each one breaks, and W12.7t to W12.7y add theirs beside it). A test switches one on for a scenario in either of
/// two ways, and both reach the hosts the same way:
///
/// - `MCPScenario.with(catalog: .withFixturesSeeding(fault))`, when the test calls a body that takes the catalog;
/// - `HostSeededFault.$switchedOn.withValue(fault) { ... }` around a generic body that starts its own scenario, so the
///   body runs unchanged.
///
/// The scenario passes the option only to the hosts whose role the fault acts in (`host`): an agent host serving the
/// fixtures or its own composition, or an app host's writer. A host refuses a fault it cannot serve, so a fault routed
/// to the wrong host fails the launch instead of seeding nothing.
///
/// ```swift
/// try await HostSeededFault.$switchedOn.withValue(.wrongAnnotation) {
///     try await AnnotationsGeneric.annotationsTellTheTruth(toolCase: FixtureStepToolTests.toolCase, era: .modern)
/// }
/// ```
enum HostSeededFault: String, Sendable, CaseIterable {
    /// AA-G2's: `fixture_device_preference` answers a value its listed output schema does not allow.
    case schemaMismatch = "schema-mismatch"
    /// AA-G4's: `fixture_step` listed idempotent while each call adds a message.
    case wrongAnnotation = "wrong-annotation"
    /// AA-G5's: the app writes every grant at Read and Send whatever scope the user chose.
    case unenforcedScope = "unenforced-scope"
    /// AA-G7's: a call that succeeded leaves no activity row.
    case missingAuditRow = "missing-audit-row"
    /// AA-G18's: `fixture_numbers`' page cursor opens for any client.
    case leakedToken = "leaked-token"
    /// AA-G17's: `fixture_whoami` answers the display name it read in its error's text.
    case untrustedTextInError = "untrusted-text-in-error"

    /// The fault the hosts of the scenarios this task starts run with, `nil` for none; a scenario's own
    /// `ServedCatalog.withFixturesSeeding` takes its place.
    @TaskLocal static var switchedOn: HostSeededFault?

    /// The role of the host whose code carries the fault.
    var host: HostRoleArgument {
        switch self {
        case .schemaMismatch, .wrongAnnotation, .missingAuditRow, .leakedToken, .untrustedTextInError: .agent
        case .unenforcedScope: .app
        }
    }

    /// The options a host of `role` launches with when `fault` is seeded: `--seeded-fault` when the fault acts in that
    /// role, none otherwise.
    static func arguments(_ fault: HostSeededFault?, for role: HostRoleArgument) -> [String] {
        guard let fault, fault.host == role else {
            return []
        }
        return ["--seeded-fault", fault.rawValue]
    }
}
