import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// 17.5's seeded faults for AA-G4 and AA-G5 (W12.7i; W12.7s to W12.7y add theirs): each generic body, run unchanged on
/// a case its fault reaches with every host of the scenario running that fault (`HostSeededFault`), fails through its
/// own oracle, so the generic test is shown to catch the mistake it claims to. Only the body's expectations count as
/// the known failure: a thrown error or a crash of the scenario still fails the test, and a body that passes under its
/// fault fails it too ("known issue was not recorded"). Without the fault the same body and case pass in the generated
/// suites. The tests each build their own `ProcessRig`, scratch scope and `ServerFarm` tenant, as the generated suites
/// do, and hold a generic case slot while they run (`.genericCaseSlot`, its reason at `GenericCaseSlots`).
@Suite(.scratchDirectory, .genericCaseSlot)
struct SeededFaultGenericTests {
    /// AA-G4 `annotationsTellTheTruth` fails when `fixture_step`, which asks in Fabric and adds a message on each call,
    /// is listed idempotent: its second identical call posts a step again.
    @Test func annotationsTellTheTruthFailsOnAWrongAnnotation() async throws {
        // Arrange
        let fault = HostSeededFault.wrongAnnotation

        // Act
        // Assert
        try await Self.failsThroughItsOracle(under: fault) {
            try await AnnotationsGeneric.annotationsTellTheTruth(toolCase: FixtureStepToolTests.toolCase, era: .modern)
        }
    }

    /// AA-G5 `scopeIsEnforcedInEveryLayer` fails when the app writes a Read Only approval at Read and Send: the client
    /// lists `fixture_step` and its call is not refused with `scope_insufficient`.
    @Test func scopeIsEnforcedInEveryLayerFailsOnAnUnenforcedScope() async throws {
        // Arrange
        let fault = HostSeededFault.unenforcedScope

        // Act
        // Assert
        try await Self.failsThroughItsOracle(under: fault) {
            try await ArgumentsGeneric.scopeIsEnforcedInEveryLayer(toolCase: FixtureStepToolTests.toolCase, era: .modern)
        }
    }

    /// Runs `body` with `fault` switched on for every host its scenario launches, and passes only when the body records
    /// at least one failed expectation and nothing else goes wrong.
    private static func failsThroughItsOracle(
        under fault: HostSeededFault, isolation: isolated (any Actor)? = #isolation, sourceLocation: SourceLocation = #_sourceLocation,
        _ body: () async throws -> Void
    ) async throws {
        try await withKnownIssue("the generic test catches the seeded \(fault.rawValue)", sourceLocation: sourceLocation) {
            try await HostSeededFault.$switchedOn.withValue(fault) {
                try await body()
            }
        } matching: { issue in
            if case .expectationFailed = issue.kind {
                return true
            }
            return false
        }
    }
}
