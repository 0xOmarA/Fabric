/// The forging client's unsafe island (BB 1.6): the calls of the platform legs' forging client that take pointers,
/// as source text that `AccessProbePrograms.forgingClient` compiles beside the client's main with the package's strict
/// settings. Lint reads this text line by line, so it lives in a file of its own on the island list, and the main holds
/// no unsafe code.
///
/// The client waits until its parent has replaced itself with another program: `kevent` watches the parent's
/// `NOTE_EXEC` through a `struct kevent` passed by pointer, and `proc_pidpath` fills a buffer with the parent's
/// executable path, so an exec before the watch began is seen in the path and one after it wakes the wait. It also
/// reads its own hello back as a property list to add forged members, and `PropertyListSerialization`'s only reader
/// takes the format as an out-pointer.
///
/// Safety: the `kevent` structures and the path buffer are locals that outlive their calls, `proc_pidpath` is told
/// the buffer's size, and the format out-pointer is nil.
enum ForgingClientCalls {
    /// The source file, compiled into the client as `ProbeCalls.swift`.
    static let source = #"""
        import Darwin
        import Foundation

        /// How a wait for the parent's exec ended.
        enum ExecWait {
            /// The parent runs the target.
            case ran
            /// The parent exited first.
            case exited
            /// The kernel refused the event queue or the watch.
            case unwatchable
        }

        /// The forging client's calls that take pointers, behind functions that take and return plain values.
        enum ProbeCalls {
            /// Returns once `pid` runs `target`: the exec event is registered first, then the path is read, so an exec
            /// before the registration is seen in the path and one after it wakes the wait; no clock is involved.
            static func awaitExec(of pid: Int32, into target: String) -> ExecWait {
                let queue = kqueue()
                guard queue >= 0 else {
                    return .unwatchable
                }
                defer { close(queue) }
                var change = unsafe kevent(
                    ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXEC) | UInt32(NOTE_EXIT), data: 0,
                    udata: nil)
                guard unsafe kevent(queue, &change, 1, nil, 0, nil) == 0 else {
                    return .unwatchable
                }
                while resolved(executablePath(of: pid)) != resolved(target) {
                    var event = unsafe kevent()
                    guard unsafe kevent(queue, nil, 0, &event, 1, nil) == 1, unsafe event.fflags & UInt32(NOTE_EXIT) == 0 else {
                        return .exited
                    }
                    guard unsafe kevent(queue, &change, 1, nil, 0, nil) == 0 else {
                        return .unwatchable
                    }
                }
                return .ran
            }

            /// The property list `data` holds, or nil when it holds none.
            static func propertyList(from data: Data) -> Any? {
                try? unsafe PropertyListSerialization.propertyList(from: data, format: nil)
            }

            /// `path` with its symbolic links resolved.
            private static func resolved(_ path: String) -> String {
                URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false)
            }

            /// The executable `pid` runs, or an empty path when the kernel names none.
            private static func executablePath(of pid: Int32) -> String {
                var buffer = [CChar](repeating: 0, count: 4 * 1024)
                let length = buffer.withUnsafeMutableBufferPointer { unsafe proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
                guard length > 0 else {
                    return ""
                }
                return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        """#
}
