internal import FabricCore
internal import Foundation

/// Blocking store work of test support on threads of its own (docs/TESTING.md 2: never on the cooperative pool or the
/// main actor), so a hundred parallel tests creating stores never starve the pool their own code needs. Tests that run
/// a blocking store step themselves (a power-cut matrix creating an account store) use it too.
package enum BlockingThread {
    /// Runs `work` on a new thread named `label` and returns its result. The caller waits at an external wait, so a
    /// tracked caller counts as idle meanwhile and a manual clock's `settle()` does not wait for the thread.
    package static func run<Value: Sendable>(_ label: String, _ work: @escaping @Sendable () -> Value) async -> Value {
        await ExternalWait.wait(on: label) { (resumer: TrackedResumer<Value, Never>) in
            start(label) { _ = resumer.resume(returning: work()) }
        }
    }

    /// Starts `work` on a new thread named `label` and returns at once.
    static func start(_ label: String, _ work: @escaping @Sendable () -> Void) {
        let thread = Thread(block: work)
        thread.name = label
        thread.start()
    }
}
