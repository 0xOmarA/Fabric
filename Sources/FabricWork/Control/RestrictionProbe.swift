package import FabricCore
package import FabricStore
internal import os

/// The owner's two ways of ending `accountRestricted` parks, each in its own transaction (CR-W0-17): reopening
/// every one of them once a lock is known to have lifted, and probing a suspension with the oldest one.
///
/// A probe reopens the oldest parked intent and follows the store until the engine settles it. Refused again with
/// the restriction, it is parked again and nothing else moves; ended any other way, the restriction no longer
/// refuses the account's work, so every other restricted park is reopened too. How often a probe runs is the
/// runtime's choice (at the owner's start and then at the maintenance profile's cap, so a suspended account makes
/// one refused request an hour, client-server API "Account locking": "rate-limited requests ... to detect when the
/// lock has been lifted").
///
/// ```swift
/// let probe = RestrictionProbe(writer: writer, readers: readers, feed: feed, kinds: kinds, context: contexts)
/// if case .lifted(_, let released) = try await probe.probe() { ... }
/// ```
package struct RestrictionProbe: Sendable {
    /// The origin of the probe's and the release's transactions.
    package static let job = JobName("work.restrictionRelease")

    /// The lease's writer.
    private let writer: FencedWriter
    /// The lease's readers.
    private let readers: ReaderPool
    /// The writer's change feed, which tells the probe the engine moved its intent.
    private let feed: ChangeFeed
    /// The reopening rules.
    private let release: RestrictedWorkRelease
    /// The commit context of each transaction.
    private let context: WriteContextSource
    /// The lease's clocks, which stamp a context without attention facts.
    private let time: TimeSource

    /// A probe over the lease's writer, readers and feed, reopening intents of `kinds`.
    package init(
        writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, kinds: IntentKindRegistry, context: WriteContextSource,
        time: TimeSource
    ) {
        self.writer = writer
        self.readers = readers
        self.feed = feed
        release = RestrictedWorkRelease(kinds: kinds)
        self.context = context
        self.time = time
    }

    /// Reopens every intent parked `accountRestricted`; returns them, oldest first.
    package func releaseAll() async throws(StoreFailure) -> [IntentID] {
        let release = release
        return try await writer.write(.job(Self.job, TraceID.random()), context: context.context(on: time)) { txn throws(StoreFailure) in
            try release.release(in: &txn)
        }.value
    }

    /// Reopens the oldest restricted park and waits until the engine settles it; when the server no longer refuses
    /// it, reopens every other restricted park too.
    package func probe() async throws(StoreFailure) -> ProbeOutcome {
        let release = release
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        let reopened = try await writer.write(.job(Self.job, TraceID.random()), context: context.context(on: time)) { txn throws(StoreFailure) in
            try release.reopenOldest(in: &txn)
        }.value
        guard let probe = reopened else {
            return .nothingParked
        }
        Log.intents.info("intent \(probe.description, privacy: .public) reopened to probe an account restriction")
        while true {
            let verdict = try await readers.read { snapshot throws(StoreFailure) in
                try RestrictedWorkRelease.probeVerdict(of: probe, in: snapshot)
            }.value
            switch verdict {
            case .refused:
                return .refused(probe)
            case .notRefused:
                return .lifted(probe: probe, released: try await releaseAll())
            case .unsettled:
                guard await wakeups.next() != nil else {
                    return .interrupted(probe)
                }
                _ = subscription.drain()
            }
        }
    }
}

/// How a probe ended.
package enum ProbeOutcome: Sendable, Equatable {
    /// No intent is parked `accountRestricted` (or none this build can reopen): nothing to probe.
    case nothingParked
    /// The server refused the probe with the restriction again; it is parked again.
    case refused(IntentID)
    /// The probe ended without the restriction; every other restricted park was reopened.
    case lifted(probe: IntentID, released: [IntentID])
    /// The waiting task was cancelled before the probe settled; the reopened intent runs on with the engine.
    case interrupted(IntentID)
}
