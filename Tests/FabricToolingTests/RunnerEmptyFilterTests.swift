import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/test-target.sh` runs one filter over several targets, as the lead's merge check runs it: a target in which
/// the filter selects no test is no failure when another target ran the suites it names, and a filter that selects no
/// test in any of them exits 69 (Swift Testing's status for that). A process that exits 69 after starting a test is no
/// empty selection and fails the run by name.
///
/// The planted tests are a package of their own in the test's scratch folder with two test targets, with copies of the
/// script and its checkers, built and run there by the real `swift build` and test helper (its own build folder, as in
/// ``RunnerEndedTests``).
@Suite(.scratchDirectory)
struct RunnerEmptyFilterTests {
    /// The first target's tests: one that passes, one that ends its process with status 69 after it started.
    static let alpha = """
        import Foundation
        import Testing

        @Test func alphaPasses() {
            #expect(Bool(true))
        }

        @Test func exitsWithNoTestsStatus() {
            exit(69)
        }

        """

    /// The second target's test, which passes.
    static let beta = """
        import Testing

        @Test func betaPasses() {
            #expect(Bool(true))
        }

        """

    /// One filter over both targets: matched in one, in none, and by a test that exits 69.
    @Test func aTargetTheFilterLeavesEmptyFailsOnlyWhenNoTargetRanATest() async throws {
        // Arrange
        let package = try PlantedPackage([("AlphaTests", Self.alpha), ("BetaTests", Self.beta)])

        // Act
        let inOne = try await package.run("alphaPasses")
        let inNone = try await package.run("noTestHasThisName")
        let exitsAfterStarting = try await package.run("exitsWithNoTestsStatus")

        // Assert
        #expect(inOne.status == 0, "\(inOne.output)")
        #expect(inOne.output.contains("test-target.sh: BetaTests has no test that the arguments select"), "\(inOne.output)")
        #expect(inOne.output.contains("Test run with 1 test"), "\(inOne.output)")
        #expect(inNone.status == 69, "\(inNone.output)")
        #expect(inNone.output.contains("test-target.sh: no bundle ran a test"), "\(inNone.output)")
        #expect(exitsAfterStarting.status == 1, "\(exitsAfterStarting.output)")
        #expect(
            exitsAfterStarting.output.contains("test-target.sh: AlphaTests: the test process exited 69 (no test selected), but 1 tests started: ")
                && exitsAfterStarting.output.contains("exitsWithNoTestsStatus()"), "\(exitsAfterStarting.output)")
        #expect(exitsAfterStarting.output.contains("test-target.sh: failed: AlphaTests"), "\(exitsAfterStarting.output)")
    }
}
