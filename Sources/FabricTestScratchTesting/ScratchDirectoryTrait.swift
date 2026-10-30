internal import FabricTestScratch
internal import Foundation
package import Testing

/// Gives every test case it applies to a scratch scope of its own (`withScratchDirectory`), deleted when the case
/// ends, passes, fails, throws or is cancelled.
///
/// On a test it scopes each of its cases; on a suite it scopes every test case of the suite and of its nested
/// suites, never the suite as a whole. Inside the case, `TestScratch.folder()` is the case's folder and
/// `TestScratch.newFolder(named:)` makes fresh folders inside it, so fixtures, servers and stores that live for
/// the whole test take their folders without being handed one.
///
/// ```swift
/// @Suite(.scratchDirectory) struct StoreReopenTests {
///     @Test func storeReopensAfterAClose() async throws {
///         let folder = try TestScratch.newFolder(named: "store")
///     }
/// }
/// ```
///
/// This module is linked by test targets only: it imports `Testing`, which the test-support targets linked into
/// test executables must not (BB G4).
package struct ScratchDirectoryTrait: TestTrait, SuiteTrait, TestScoping {
    /// A trait; `.scratchDirectory` reads better at call sites.
    package init() {}

    /// A suite's trait reaches every test inside it.
    package var isRecursive: Bool { true }

    /// Scopes each test case; a suite or a test function as a whole gets no folder of its own.
    package func scopeProvider(for test: Test, testCase: Test.Case?) -> ScratchDirectoryTrait? {
        testCase == nil ? nil : self
    }

    /// Runs the test case inside a scope named after the test, rethrowing the case's own error unchanged so
    /// Swift Testing reports it (and recognises `#require` failures) as if no scope were there.
    ///
    /// The case also runs as `RunningTest.test(id:)` with the test's event-stream ID, so the harness's pending
    /// waits name the test they belong to when the runner's watchdog reports a hang.
    @concurrent package func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        try await RunningTest.$current.withValue(.test(id: String(describing: test.id))) { () async throws in
            do throws(ScratchScopeFailure<any Error>) {
                try await withScratchDirectory(named: test.name) { (_: URL) async throws in try await function() }
            } catch {
                switch error {
                case .scratch(let failure): throw failure
                case .body(let failure): throw failure
                }
            }
        }
    }
}

/// The `.scratchDirectory` spelling of the trait at call sites.
extension Trait where Self == ScratchDirectoryTrait {
    /// A scratch scope for every test case the trait applies to (`ScratchDirectoryTrait`).
    package static var scratchDirectory: Self { ScratchDirectoryTrait() }
}
