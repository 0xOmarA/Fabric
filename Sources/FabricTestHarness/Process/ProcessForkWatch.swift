internal import Foundation

/// Waits for a process that need not be this process's child to start a child of its own, as a kernel event
/// (ES 1.13.1).
///
/// The lifeline wrapper forks its reader before it prints anything or replaces itself with the program, but the reader
/// forks its `cat` on its own schedule. A test that counts the processes a lifeline started takes its count once the
/// reader has forked, which `firstChild(of:)` awaits as the kernel's `NOTE_FORK` event; nothing polls the process
/// table and there is no deadline.
package enum ProcessForkWatch {
    /// The processes whose parent is `pid` now, from the kernel's process table; empty for a process that is gone.
    package static func children(of pid: Int32) -> [Int32] {
        KernelCalls.children(of: pid)
    }

    /// Returns once process `pid` has a child (at once when it has one already) or has exited. The wait blocks a
    /// thread of its own, not one of the cooperative pool.
    package static func firstChild(of pid: Int32) async -> ForkOutcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<ForkOutcome, Never>) in
            Thread.detachNewThread {
                continuation.resume(returning: KernelCalls.blockUntilForked(pid))
            }
        }
    }
}
