import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// Exercise the same check against a deliberately incorrect response. Only the expected
/// assertion may fail. A setup error, a crash or a passing check is a test failure.
@Suite(.scratchDirectory, .genericCaseSlot)
struct SeededFaultGenericTests {
    /// AA-G4 `annotationsTellTheTruth` fails when `fixture_step`, which asks in Fabric and adds a message on each call,
    /// is listed idempotent: its second identical call posts a step again.
    @Test func annotationsTellTheTruthFailsOnAWrongAnnotation() async throws {
        let fault = HostSeededFault.wrongAnnotation

        try await Self.failsThroughItsOracle(under: fault) {
            try await CatalogScenarioTests.annotationsTellTheTruth(toolCase: FixtureStepToolTests.toolCase, era: .modern)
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
