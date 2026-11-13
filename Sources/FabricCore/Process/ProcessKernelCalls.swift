internal import Foundation

/// The kernel's figures about a process that come back only through a pointer: FabricCore's unsafe island (BB 1.6).
///
/// `proc_pid_rusage` and `proc_pidinfo(PROC_PIDTBSDINFO)` fill C structures through pointers, and no system interface
/// answers a process's physical footprint, its parent or its start time without one. Every reader in the package calls
/// these two, so each call exists once: the app's, the test host's and a test process's own footprint (`AppFootprint`,
/// `OwnFootprint`, `ProcessFootprint`), the agent-access client measurement (`SystemProcessTable`) and the test
/// harness's process status (`ProcessController`). `proc_pidpath` and `sysctl(KERN_PROCARGS2)` write a process's
/// executable path and its arguments into a buffer through a pointer, and no other interface answers them for a process
/// LaunchServices does not know (the headless role, which is no application): `RunningProcessProbe` confirms what a pid
/// is with them before anything signals it. The values leave the file as plain Swift values.
///
/// ```swift
/// let figures = try ProcessKernel.footprint()      // figures.current, figures.lifetimeMaximum
/// let record = ProcessKernel.record(of: pid)       // nil once the process is gone
/// let path = ProcessKernel.executablePath(of: pid) // "/Applications/Fabric.app/Contents/MacOS/Fabric"
/// let arguments = ProcessKernel.arguments(of: pid) // ["/Applications/…/Fabric", "--fabric-role=agent"]
/// ```
///
/// Safety: each call fills a local structure of exactly the type its flavor writes, `proc_pidinfo` is told that
/// structure's size, and an answer shorter than the structure counts as none. `proc_pidpath` and `sysctl` are told the
/// size of the local buffer they write, and only the bytes they report written are read (`ProcessArguments` parses the
/// arguments as plain bytes).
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

    /// The path of the executable process `pid` runs, from `proc_pidpath`, which writes it into a local buffer of
    /// `PROC_PIDPATHINFO_MAXSIZE` bytes through a pointer; nil when the process is gone or the kernel answered nothing.
    package static func executablePath(of pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(4 * MAXPATHLEN))
        let length = unsafe proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else {
            return nil
        }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    /// The arguments process `pid` was started with, its `argv` from the executable's name on, from
    /// `sysctl(KERN_PROCARGS2)`, which writes the argument count and the strings into a local buffer through a pointer;
    /// nil when the process is gone or not this user's, or the answer does not parse (`ProcessArguments`).
    package static func arguments(of pid: Int32) -> [String]? {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard unsafe sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard unsafe sysctl(&name, 3, &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        return ProcessArguments.parse(buffer.prefix(size))
    }
}

/// The arguments in a `KERN_PROCARGS2` answer, read as plain bytes: the argument count (a 32-bit little-endian
/// integer, as on every Mac), the executable's path and its terminating zero, zero padding, then that many
/// zero-terminated arguments, `argv[0]` first.
package enum ProcessArguments {
    /// The arguments `bytes` hold, or nil when they hold fewer than the count says.
    package static func parse(_ bytes: some Collection<UInt8>) -> [String]? {
        let bytes = Array(bytes)
        let width = MemoryLayout<Int32>.size
        guard bytes.count >= width else {
            return nil
        }
        let count = bytes.prefix(width).reversed().reduce(0) { $0 << 8 | Int($1) }
        var index = width
        while index < bytes.count, bytes[index] != 0 {
            index += 1
        }
        while index < bytes.count, bytes[index] == 0 {
            index += 1
        }
        var arguments: [String] = []
        while arguments.count < count {
            guard index < bytes.count, let end = bytes[index...].firstIndex(of: 0) else {
                return nil
            }
            arguments.append(String(decoding: bytes[index..<end], as: UTF8.self))
            index = end + 1
        }
        return arguments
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
