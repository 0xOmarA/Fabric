import Dispatch
import Foundation
import Synchronization

/// A process's exit observed as a kernel event (agent access 3.2 step 4, the bridge's own parent watch): a process
/// source (`kqueue`'s `NOTE_EXIT`) fires when the process ends, and a process that ended or is a zombie before the
/// source is registered gets a synthetic exit from libdispatch, so nothing polls the process table and there is no
/// deadline. A process that never ends leaves the wait to the runner's no-progress watchdog, which names the check.
///
/// ```swift
/// kill(launcher, SIGKILL)
/// await ProcessExit.of(launcher)
/// await ProcessExit.of(bridge)
/// ```
enum ProcessExit {
    /// Returns once process `pid` has exited.
    static func of(_ pid: Int32) async {
        let queue = DispatchQueue(label: "app.fabric.platform.process-exit")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ExitResumption(continuation)
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            source.setEventHandler {
                source.cancel()
                once.resume()
            }
            source.activate()
        }
    }
}

/// The continuation of one exit wait, resumed by the first exit event only.
private final class ExitResumption: Sendable {
    /// The continuation until it is resumed.
    private let continuation: Mutex<CheckedContinuation<Void, Never>?>

    /// Holds `continuation`.
    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = Mutex(continuation)
    }

    /// Resumes the continuation the first time; later calls do nothing.
    func resume() {
        continuation.withLock { held in
            defer { held = nil }
            return held
        }?.resume()
    }
}

extension WatchedRun {
    /// The first line of stdout starting with one of `prefixes`, read at once and after every write to the stdout file
    /// (`SignalWait`), or `nil` once process `pid` (the program that writes the line) exits without it. There is no
    /// deadline: a program that neither writes nor exits is the hang the watchdog names.
    func line(startingWith prefixes: [String], whileRuns pid: Int32) async throws(PlatformCheckError) -> String? {
        try await SignalWait.until(output, orExitOf: pid) {
            standardOutput.split(separator: "\n").first { line in prefixes.contains { line.hasPrefix($0) } }.map(String.init)
        }
    }
}
