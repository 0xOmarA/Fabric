internal import CoreFoundation

/// Where a quit the app starts by itself begins: on a turn of the main run loop of its own, never inside a job of the
/// main dispatch queue (A13, 2026-11-16).
///
/// AppKit's `terminate:` asks the delegate, which answers `.terminateLater` while accounts yield, and the role's task
/// replies on the main actor once they have; meanwhile AppKit spins the run loop. The main actor's jobs run on the main
/// dispatch queue, which is serial: while one of its jobs is running, no other can, nested run loop or not. A quit begun
/// inside such a job (a main-actor task, `DispatchQueue.main.async`, or a quit Apple event a process sends itself from
/// one, which the Apple Event Manager hands to the handler on the same stack) therefore waits for a reply that can never
/// run, and the app stays up for good: the A13 row's quit event, and a quit the agent passed on (`quitRequested`). A block
/// the run loop performs (`CFRunLoopPerformBlock`) runs outside the queue, so the queue drains inside AppKit's wait as it
/// does for the Quit menu item, whose click AppKit dispatches from the run loop.
///
/// ```swift
/// RunLoopQuitTurn().start { NSApplication.shared.terminate(nil) }
/// ```
package protocol QuitStarting: Sendable {
    /// Runs `quit` on the main thread on a run-loop turn of its own, after the caller returns.
    func start(_ quit: @escaping @MainActor () -> Void)
}

/// The main run loop's turn: `CFRunLoopPerformBlock` in the common modes, then a wake-up so an idle loop runs it at once.
package struct RunLoopQuitTurn: QuitStarting {
    /// The turn.
    package init() {}

    /// Schedules `quit` on the main run loop.
    package func start(_ quit: @escaping @MainActor () -> Void) {
        let main = CFRunLoopGetMain()
        CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated {
                quit()
            }
        }
        CFRunLoopWakeUp(main)
    }
}
