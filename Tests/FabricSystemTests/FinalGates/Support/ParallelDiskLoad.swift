import Darwin
import Foundation
import Synchronization

/// The parallel-writer load of attack X2 (`docs/architecture/attacks/performance-and-resilience.md`): three sequential
/// writers (`dd`, 4 MiB blocks) on the volume of the scratch folder, under which a one-row power-safe commit took p95
/// 92 ms on this machine. BB-A23's reports run the echo (`EchoUnderDiskLoadReportTests`) and the poster
/// (`PosterUnderDiskLoadReportTests`) under it (backbone 9.1, PN 1.15, R1-P7).
///
/// Each writer rewrites its own 256 MiB file in a loop (`dd` from `/dev/zero`), so the load lasts until `stop()` while
/// the disk space it holds stays at 768 MiB; the files go when the scratch folder does. Only a report suite starts it:
/// it is a real load on the Mac's disk, never part of a run that gates.
///
/// ```swift
/// let load = try ParallelDiskLoad.start(in: folder)
/// defer { _ = load.stop() }
/// ```
final class ParallelDiskLoad: Sendable {
    /// The writers of X2.
    static let writers = 3
    /// The block size of X2's `dd`.
    static let blockMegabytes = 4
    /// Blocks per pass of one writer: 256 MiB, rewritten in place.
    static let blocksPerPass = 64

    /// The running `dd` of each writer, and whether the load was stopped.
    private let state = Mutex(LoadState())

    /// Starts the writers, each in `folder`.
    static func start(in folder: URL) throws -> ParallelDiskLoad {
        let load = ParallelDiskLoad()
        for index in 0..<writers {
            let file = folder.appending(path: "x2-writer-\(index).bin", directoryHint: .notDirectory)
            let thread = Thread { load.write(file, writer: index) }
            thread.name = "x2-writer-\(index)"
            thread.start()
        }
        return load
    }

    /// No writer yet.
    private init() {}

    /// Stops every writer (the running `dd` of each is terminated) and returns the passes they completed in all; the
    /// writers' threads end on their own once their `dd` has exited.
    @discardableResult
    func stop() -> Int {
        let running = state.withLock { state in
            state.stopped = true
            return Array(state.running.values)
        }
        for pid in running {
            kill(pid, SIGTERM)
        }
        return state.withLock { $0.passes }
    }

    /// One writer: runs `dd` over `file` pass after pass until the load stops.
    private func write(_ file: URL, writer: Int) {
        while true {
            let process = Process()
            process.executableURL = URL(filePath: "/bin/dd")
            process.arguments = ["if=/dev/zero", "of=\(file.path(percentEncoded: false))", "bs=\(Self.blockMegabytes)m", "count=\(Self.blocksPerPass)"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let started: Bool = state.withLock { state in
                guard !state.stopped else {
                    return false
                }
                guard (try? process.run()) != nil else {
                    return false
                }
                state.running[writer] = process.processIdentifier
                return true
            }
            guard started else {
                break
            }
            process.waitUntilExit()
            let completed = process.terminationReason == .exit && process.terminationStatus == 0
            state.withLock { state in
                state.running[writer] = nil
                if completed {
                    state.passes += 1
                }
            }
        }
    }
}

/// What the load's writers are doing.
private struct LoadState {
    /// Whether `stop()` was called.
    var stopped = false
    /// The process ID of the `dd` each writer runs now.
    var running: [Int: pid_t] = [:]
    /// Passes completed.
    var passes = 0
}
