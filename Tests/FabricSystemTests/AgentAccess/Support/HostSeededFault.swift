/// One of 17.5's seeded faults, as `FabricHost --seeded-fault` names it (agent access 17.5; W12.7i, W12.7s to W12.7y add
/// theirs beside the host's `SeededFault` cases): a test switches one on around a generic body, and every host the
/// scenarios of that task launch, app and agent alike, runs with it, so the body meets the mistake it claims to catch
/// with no change to its own code. A scenario started outside `switchedOn`'s scope runs with none.
///
/// ```swift
/// try await HostSeededFault.$switchedOn.withValue(.untrustedTextInError) {
///     try await MCPScenario.with(catalog: .withFixtures) { kit in ... }
/// }
/// ```
enum HostSeededFault: String, Sendable, CaseIterable {
    /// AA-G17's untrusted text in an error: `fixture_whoami` answers the display name it read in its error's text.
    case untrustedTextInError = "untrusted-text-in-error"

    /// The fault the hosts of the scenarios this task starts run with, `nil` for none.
    @TaskLocal static var switchedOn: HostSeededFault?

    /// The host options of the fault switched on now, none without one.
    static var arguments: [String] {
        switchedOn.map { ["--seeded-fault", $0.rawValue] } ?? []
    }
}
