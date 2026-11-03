import Dispatch
import Foundation
import System

/// Waiting on signals only, never on a clock (DESIGN.md 4.2: "on-screen waits are on signals"; the owner's test
/// rules): a check that needs another process to have done something waits for the file-system event that process's
/// write causes, or for that process's exit, whichever comes first.
///
/// A record file the probe writes (atomically, by rename) changes its folder; a response line the driver appends
/// extends its file. Each such event, and once the wait starts, asks `ready` again; the process's exit ends the wait
/// with nothing, so a crashed probe or driver fails the check at once instead of leaving it waiting.
///
/// ```swift
/// let shown = try await SignalWait.until(bundle.results, orExitOf: pid) { try bundle.records().first { $0.kind == .glassShellShown } }
/// ```
enum SignalWait {
    /// What woke the wait.
    private enum Event: Sendable {
        /// The watched file or folder changed.
        case changed
        /// The process exited.
        case exited
    }

    /// `ready`'s first value, asked at once and after every change of `watched` (a file or a folder that exists); nil
    /// when the process `pid` exits first. A process that is gone already (or never started: LaunchServices reports
    /// pid -1 for an application that could not launch) gets one look at `ready` and no wait.
    static func until<Value>(
        _ watched: URL, orExitOf pid: Int32, _ ready: () throws(PlatformCheckError) -> Value?
    ) async throws(PlatformCheckError) -> Value? {
        guard pid > 0, Processes.isAlive(pid) else {
            return try ready()
        }
        let descriptor: FileDescriptor
        do {
            descriptor = try FileDescriptor.open(FilePath(watched.path(percentEncoded: false)), .readOnly, options: [.eventOnly])
        } catch {
            throw .fileFailed("cannot watch \(watched.path(percentEncoded: false)): \(error)")
        }
        let queue = DispatchQueue(label: "app.fabric.platform.signal-wait")
        let (events, continuation) = AsyncStream<Event>.makeStream()
        let changes = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor.rawValue, eventMask: [.write, .extend, .rename, .link], queue: queue)
        changes.setEventHandler { continuation.yield(.changed) }
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exit.setEventHandler { continuation.yield(.exited) }
        changes.resume()
        exit.resume()
        defer {
            changes.cancel()
            exit.cancel()
            continuation.finish()
            try? descriptor.close()
        }
        if let value = try ready() {
            return value
        }
        guard Processes.isAlive(pid) else {
            return nil
        }
        for await event in events {
            if let value = try ready() {
                return value
            }
            if case .exited = event {
                return nil
            }
        }
        return nil
    }
}
