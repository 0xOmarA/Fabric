internal import Darwin
internal import Dispatch
internal import Foundation

/// One launch's decision at the installation boundary, before a role may compose a store or a service.
enum UpdateRoleAdmission {
    case running(UpdateFileLock)
    case replaced
    case parked
}

extension UpdateInstallation {
    func roleAdmission(stamp: String, diskMatches: () -> Bool = { false }) throws -> UpdateRoleAdmission {
        if let journal = try journal() {
            switch journal.phase {
            case .draining, .prepared, .exchanged, .rollingBack, .repair:
                return .parked
            case .aborted:
                guard stamp == journal.old.stamp || diskMatches() else { return .replaced }
            case .dataMayOpen:
                guard stamp == journal.new.stamp else { return .replaced }
            case .finished:
                guard stamp == journal.new.stamp || diskMatches() else { return .replaced }
            }
        }
        if let lock = try admit(stamp: stamp, diskMatches: diskMatches) { return .running(lock) }
        return .parked
    }
}

/// The vnode is watched before reading state so a transition cannot fall between a read and registration.
final class UpdateGateChanges: Sendable {
    let events: AsyncStream<Void>
    private let source: any DispatchSourceFileSystemObject
    private let continuation: AsyncStream<Void>.Continuation

    init(_ directory: URL) throws {
        let descriptor = unsafe open(directory.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw UpdateProblem.protectedLocation }
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete],
            queue: DispatchQueue(label: "app.fabric.updates.gate"))
        let continuation = continuation
        source.setEventHandler { continuation.yield() }
        source.setCancelHandler { _ = close(descriptor) }
        source.resume()
    }

    /// Merge the coordinator's exit into the filesystem wakeups. Lock acquisition still determines ownership.
    struct ExitWatch: Sendable {
        let cancel: @Sendable () -> Void
    }

    func watchExit(of process: Int32) -> ExitWatch {
        let watcher = DispatchSource.makeProcessSource(identifier: process, eventMask: .exit,
                                                        queue: DispatchQueue(label: "app.fabric.updates.coordinator"))
        let continuation = continuation
        watcher.setEventHandler { continuation.yield() }
        watcher.resume()
        return ExitWatch(cancel: { watcher.cancel() })
    }

    deinit {
        source.cancel()
        continuation.finish()
    }
}
