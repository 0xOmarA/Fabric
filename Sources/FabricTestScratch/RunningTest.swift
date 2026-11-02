/// The test the current task works for, so a harness record that outlives one call can name it.
///
/// The `.scratchDirectory` trait (FabricTestScratchTesting) sets it for every test case it scopes, with the test's ID
/// as Swift Testing writes it into the event stream (`Module.Suite/name()/File.swift:line:column`). The harness's
/// pending-wait registry (FabricTestHarness `PendingWaits`) stamps each wait with it, so when the runner's
/// no-progress watchdog stops a hung run (docs/TESTING.md section 2, Waiting) the report pairs every unfinished test
/// with what it was waiting on. Test-support modules linked into test executables cannot import Testing (BB G4), so
/// the identity travels as a task-local of this module, which both sides already depend on.
package enum RunningTest: Sendable, Equatable {
    /// No test encloses the task: code outside a scoped test case, or a `Task.detached` that dropped the value.
    case outsideAnyTest
    /// The task works for the test with this event-stream ID.
    case test(id: String)

    /// The innermost test of the current task, inherited by child tasks and `Task {}`, not by `Task.detached`.
    @TaskLocal package static var current: RunningTest = .outsideAnyTest
}
