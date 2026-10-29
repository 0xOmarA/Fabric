import Foundation
import Testing

/// Shares its type and test name with a suite of RecorderBetaTests, and its test name with OtherSuiteTests.
@Suite struct SharedNameTests {
    /// Passes; the same name exists in another suite of this module and in another module.
    @Test func same() {
        #expect(1 + 1 == 2)
    }
}

/// A second suite of the same module holding a test of the same name.
@Suite struct OtherSuiteTests {
    /// Passes.
    @Test func same() {
        #expect(Bool(true))
    }
}

/// One test per outcome the report derives.
@Suite struct OutcomeTests {
    /// Three cases; the case with value 2 fails.
    @Test(arguments: [1, 2, 3])
    func cases(value: Int) {
        #expect(value != 2)
    }

    /// Fails with one issue.
    @Test func fails() {
        #expect(Bool(false))
    }

    /// Never runs.
    @Test(.disabled("recorded as skipped"))
    func skipped() {}

    /// Records a known issue only, so it passes.
    @Test func knownIssue() {
        withKnownIssue {
            #expect(Bool(false))
        }
    }

    /// Ends the test process when RECORDER_CRASH is set, so the stream of a crash mid-run can be recorded.
    @Test func crashes() {
        if ProcessInfo.processInfo.environment["RECORDER_CRASH"] != nil {
            abort()
        }
        #expect(Bool(true))
    }
}
