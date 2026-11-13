internal import Foundation

/// The kernel's figures about a process that come back only through a pointer: FabricCore's unsafe island (BB 1.6).
///
/// `proc_pid_rusage` and `proc_pidinfo(PROC_PIDTBSDINFO)` fill C structures through pointers, and no system interface
/// answers a process's physical footprint, its parent or its start time without one. Every reader in the package calls
/// these two, so each call exists once: the app's, the test host's and a test process's own footprint (`AppFootprint`,
/// `OwnFootprint`, `ProcessFootprint`), the agent-access client measurement (`SystemProcessTable`) and the test
/// harness's process status (`ProcessController`). The values leave the file as plain Swift values.
///
/// ```swift
/// let figures = try ProcessKernel.footprint()      // figures.current, figures.lifetimeMaximum
/// let record = ProcessKernel.record(of: pid)       // nil once the process is gone
/// ```
///
/// Safety: each call fills a local structure of exactly the type its flavor writes, `proc_pidinfo` is told that
/// structure's size, and an answer shorter than the structure counts as none.
package enum ProcessKernel {
    /// This process's physical footprint now and the kernel's lifetime maximum of it, from one
    /// `proc_pid_rusage(getpid(), RUSAGE_INFO_V4)` call, which fills a `rusage_info_v4` through a pointer rebound to
    /// `rusage_info_t`.
    package static func footprint() throws(ProcessKernelFailure) -> KernelFootprint {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            unsafe pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                unsafe proc_pid_rusage(getpid(), RUSAGE_INFO_V4, rebound)
            }
        }
        guard status == 0 else {
            throw .failed(errno: errno)
        }
        return KernelFootprint(
            current: info.ri_phys_footprint, lifetimeMaximum: info.ri_lifetime_max_phys_footprint)
    }

    /// The kernel's record of process `pid` from `proc_pidinfo(PROC_PIDTBSDINFO)`, which fills a `proc_bsdinfo` through a
    /// pointer; nil when the process is not in the table or the kernel answered less than a whole record.
    package static func record(of pid: Int32) -> KernelProcessRecord? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard unsafe proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
            return nil
        }
        return KernelProcessRecord(
            parent: Int32(bitPattern: info.pbi_ppid), state: KernelProcessState(status: info.pbi_status),
            startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec)
    }
}

/// One `proc_pid_rusage` reading of this process, in bytes, before any reader folds it into a high-water mark.
package struct KernelFootprint: Sendable, Equatable {
    /// The physical footprint now (`ri_phys_footprint`).
    package let current: UInt64
    /// The kernel's own lifetime maximum (`ri_lifetime_max_phys_footprint`), which may lag `current`.
    package let lifetimeMaximum: UInt64
}

/// What the kernel's process table holds for one process (`proc_bsdinfo`).
package struct KernelProcessRecord: Sendable, Equatable {
    /// The parent's pid (`pbi_ppid`).
    package let parent: Int32
    /// The run state (`pbi_status`).
    package let state: KernelProcessState
    /// The start time, in seconds since 1970 (`pbi_start_tvsec`).
    package let startSeconds: UInt64
    /// The microseconds within that second (`pbi_start_tvusec`).
    package let startMicroseconds: UInt64
}

/// A process's run state in the kernel's table.
package enum KernelProcessState: Sendable, Equatable {
    /// Stopped by a signal (`SSTOP`).
    case stopped
    /// Exited and not yet reaped by its parent (`SZOMB`).
    case exited
    /// Being created, running or sleeping.
    case live

    /// The state a `pbi_status` names.
    init(status: UInt32) {
        self =
            switch status {
            case UInt32(SSTOP): .stopped
            case UInt32(SZOMB): .exited
            default: .live
            }
    }
}

/// Why a kernel call about this process failed.
package enum ProcessKernelFailure: Error, Sendable, Equatable {
    /// The call failed with this `errno`.
    case failed(errno: Int32)
}
