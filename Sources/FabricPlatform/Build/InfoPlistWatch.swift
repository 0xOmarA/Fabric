internal import FabricCore
internal import Foundation
internal import Synchronization
internal import os

/// A `DispatchSource` vnode watch on a bundle's `Contents/Info.plist` (PN 1.4): it yields when the file is written,
/// replaced or deleted, then watches the file that is there now.
///
/// An update can replace the whole bundle (`bundle.sh` removes the old copy and moves the new one into place), so
/// right after a deletion there may be no file to watch. The watch then looks for the file once a second for at most
/// a minute and yields once more when it reappears; an update that takes longer is found by the agent's 5-minute
/// safety pass, which reads the disk build anyway. No timer runs while the file is in place. The first source is
/// armed before the stream is returned, so a change made after `stream` returns is never missed; events are handled
/// on one serial queue, and the watch stops when the stream ends.
///
/// ```swift
/// for await _ in InfoPlistWatch.stream(file: plist) {
///     if try reader.diskBuild() != running { yieldAndExit() }
/// }
/// ```
final class InfoPlistWatch: Sendable {
    /// How often a missing file is looked for.
    static let retryInterval: Duration = .seconds(1)
    /// How many times a missing file is looked for before the watch leaves it to the safety pass.
    static let retryLimit = 60

    /// The watched plist.
    private let file: URL
    /// Where the source and the retries run.
    private let queue: DispatchQueue
    /// The stream's continuation.
    private let continuation: AsyncStream<DiskBuildChange>.Continuation
    /// What the watch is doing.
    private let current: Mutex<WatchState>

    /// A watch that has not armed yet.
    private init(file: URL, continuation: AsyncStream<DiskBuildChange>.Continuation) {
        self.file = file
        self.continuation = continuation
        queue = DispatchQueue(label: "app.fabric.platform.info-plist-watch")
        current = Mutex(.idle)
    }

    /// A stream of the changes of `file`.
    static func stream(file: URL) -> AsyncStream<DiskBuildChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: DiskBuildChange.self, bufferingPolicy: .bufferingNewest(1))
        let watch = InfoPlistWatch(file: file, continuation: continuation)
        continuation.onTermination = { _ in watch.stop() }
        watch.arm(missing: .notLookedFor)
        return stream
    }

    /// Watches the plist if it exists; otherwise looks for it again after the retry interval, up to the limit.
    private func arm(missing: MissingFile) {
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            retry(after: missing)
            return
        }
        if case .lookedFor = missing {
            continuation.yield(DiskBuildChange())
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: handle.fileDescriptor, eventMask: [.write, .delete, .rename, .extend, .attrib, .revoke], queue: queue)
        source.setEventHandler { [weak self] in
            autoreleasepool { self?.changed() }
        }
        source.setCancelHandler {
            try? handle.close()
        }
        source.resume()
        let previous = current.withLock { state in
            defer {
                if case .finished = state {} else { state = .watching(source) }
            }
            return state
        }
        switch previous {
        case .finished: source.cancel()
        case .watching(let old): old.cancel()
        case .idle, .lookingFor: break
        }
    }

    /// Schedules the next look for a missing file, unless the limit is reached or the stream ended.
    private func retry(after missing: MissingFile) {
        let attempt: Int
        switch missing {
        case .notLookedFor: attempt = 1
        case .lookedFor(let previous): attempt = previous &+ 1
        }
        guard attempt <= Self.retryLimit else {
            Log.platform.notice("the bundle's Info.plist did not reappear; the safety pass reads the disk build")
            current.withLock { state in
                if case .finished = state {} else { state = .idle }
            }
            return
        }
        let scheduled = current.withLock { state -> Bool in
            if case .finished = state {
                return false
            }
            state = .lookingFor
            return true
        }
        guard scheduled else {
            return
        }
        queue.asyncAfter(deadline: .now() + .seconds(Int(Self.retryInterval.components.seconds))) { [weak self] in
            autoreleasepool { self?.lookAgain(attempt: attempt) }
        }
    }

    /// Looks for the missing file again, unless the stream ended.
    private func lookAgain(attempt: Int) {
        let finished = current.withLock { state -> Bool in
            if case .finished = state {
                return true
            }
            return false
        }
        guard !finished else {
            return
        }
        arm(missing: .lookedFor(attempt))
    }

    /// Handles an event of the source: yields, then watches the file that is there now.
    private func changed() {
        continuation.yield(DiskBuildChange())
        arm(missing: .notLookedFor)
    }

    /// Cancels the source; nothing is armed afterwards.
    private func stop() {
        let previous = current.withLock { state in
            defer { state = .finished }
            return state
        }
        if case .watching(let source) = previous {
            source.cancel()
        }
    }
}

/// What the watch is doing.
enum WatchState: Sendable {
    /// Neither watching nor looking for the file.
    case idle
    /// A source watches the file.
    case watching(any DispatchSourceFileSystemObject)
    /// The file is missing and is looked for again.
    case lookingFor
    /// The stream ended.
    case finished
}

/// Whether a missing file has been looked for already.
enum MissingFile: Sendable {
    /// First look (at start or right after an event).
    case notLookedFor
    /// Looked for this many times.
    case lookedFor(Int)
}
