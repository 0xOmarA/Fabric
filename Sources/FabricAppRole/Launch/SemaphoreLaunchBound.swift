internal import Foundation

/// The running app's `LaunchBound`: `DispatchSemaphore.wait(timeout:)` on the system's clock (backbone 1.4.1). It is a
/// clock adapter of lint L18 (`scripts/allow/L18.txt`): the launch steps before `finishLaunching` are bounded in real
/// time because the main thread has nothing else to wait on, and the app role's entry point is the only caller.
nonisolated struct SemaphoreLaunchBound: LaunchBound {
    /// The system's bound.
    init() {}

    /// Waits on `done` until `limit` from now has passed on the system's clock.
    func wait(on done: DispatchSemaphore, within limit: Duration) -> LaunchStepEnd {
        let parts = limit.components
        let whole = parts.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        let nanoseconds = whole.partialValue.addingReportingOverflow(parts.attoseconds / 1_000_000_000)
        let deadline: DispatchTime =
            whole.overflow || nanoseconds.overflow ? .distantFuture : .now() + .nanoseconds(Int(clamping: nanoseconds.partialValue))
        switch done.wait(timeout: deadline) {
        case .success: return .finished
        case .timedOut: return .outOfTime
        }
    }
}
