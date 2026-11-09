/// One of 17.5's seeded faults, as `FabricHost --seeded-fault` names it (agent access 17.5; W12.7i, W12.7s to W12.7y add
/// theirs beside the host's `SeededFault` cases): a test switches one on around a generic body, and every host the
/// scenarios of that task launch, app and agent alike, runs with it, so the body meets the mistake it claims to catch
/// with no change to its own code. A scenario started outside `switchedOn`'s scope runs with none.
///
/// ```swift
/// try await HostSeededFault.$switchedOn.withValue(.wrongAnnotation) {
///     try await AnnotationsGeneric.annotationsTellTheTruth(toolCase: FixtureStepToolTests.toolCase, era: .modern)
/// }
/// ```
enum HostSeededFault: String, Sendable, CaseIterable {
    /// AA-G4's wrong annotation: `fixture_step` listed idempotent while each call adds a message.
    case wrongAnnotation = "wrong-annotation"
    /// AA-G5's unenforced scope: the app writes every grant at Read and Send whatever scope the user chose.
    case unenforcedScope = "unenforced-scope"

    /// The fault the hosts of the scenarios this task starts run with, `nil` for none.
    @TaskLocal static var switchedOn: HostSeededFault?

    /// The host options of the fault switched on now, none without one.
    static var arguments: [String] {
        switchedOn.map { ["--seeded-fault", $0.rawValue] } ?? []
    }
}
