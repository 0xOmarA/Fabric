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
/// After an event the watch arms on the file that is there now before it yields, so a reader of the disk build that
/// wakes on the yield reads at least what the new source watches: a replacement that lands between the event and the
/// re-arm is read by that reader, and every later change of the new file yields through the new source.
///
/// The retry interval runs on the continuous clock of the injected `TimeSource`, as a tracked root of its activity
/// (backbone 3.7, 6.4): a test on a manual clock moves through the minute by advancing it. The stream is a
/// `TrackedStream`, so its reader parks as a tracked wait. The vnode source's handlers are the outside world feeding it
/// (lint L23, allowlisted with the platform's other system event bridges).
///
/// ```swift
/// for await _ in InfoPlistWatch.stream(file: plist, time: time) {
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
    /// Where the source's events run.
    private let queue: DispatchQueue
    /// The clock the retries wait on.
    private let clock: OpenedClock
    /// The activity the retries are counted in.
    private let activity: Activity
    /// The stream's continuation.
    private let continuation: TrackedStream<DiskBuildChange>.Continuation
    /// What the watch is doing.
    private let current: Mutex<WatchState>

    /// A watch that has not armed yet, retrying on `time`.
    private init(file: URL, time: TimeSource, continuation: TrackedStream<DiskBuildChange>.Continuation) {
        self.file = file
        self.continuation = continuation
        clock = OpenedClock.continuous(of: time)
        activity = time.activity
        queue = DispatchQueue(label: "app.fabric.platform.info-plist-watch")
        current = Mutex(.idle)
    }

    /// A stream of the changes of `file`, looking for a missing file on the continuous clock of `time`.
    static func stream(file: URL, time: TimeSource) -> TrackedStream<DiskBuildChange> {
        let pair = TrackedStream<DiskBuildChange>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let watch = InfoPlistWatch(file: file, time: time, continuation: pair.continuation)
        pair.continuation.onTermination = { _ in watch.stop() }
        watch.arm(missing: .notLookedFor)
        return pair.stream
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

    /// Schedules the next look for a missing file, unless the limit is reached or the stream ended. The look is a
    /// tracked root that sleeps the retry interval on the injected clock; it is created under the lock, so the state
    /// names it before it can run, and `stop()` cancels it.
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
        let clock = clock
        let activity = activity
        current.withLock { state in
            if case .finished = state {
                return
            }
            state = .lookingFor(
                activity.root("platform.infoPlistRetry") { [weak self] in
                    guard (try? await clock.sleep(for: Self.retryInterval)) != nil else {
                        return
                    }
                    autoreleasepool { self?.lookAgain(attempt: attempt) }
                })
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

    /// Handles an event of the source: watches the file that is there now (or starts looking for it), then yields.
    private func changed() {
        arm(missing: .notLookedFor)
        continuation.yield(DiskBuildChange())
    }

    /// Cancels the source or the pending look; nothing is armed afterwards.
    private func stop() {
        let previous = current.withLock { state in
            defer { state = .finished }
            return state
        }
        switch previous {
        case .watching(let source): source.cancel()
        case .lookingFor(let look): look.cancel()
        case .idle, .finished: break
        }
    }
}

/// What the watch is doing.
enum WatchState: Sendable {
    /// Neither watching nor looking for the file.
    case idle
    /// A source watches the file.
    case watching(any DispatchSourceFileSystemObject)
    /// The file is missing and this task looks for it again after the retry interval.
    case lookingFor(Task<Void, Never>)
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
