package import FabricAPI
package import FabricCore
internal import FabricProtocol
internal import Foundation

/// The app's media repository (ES 1.5.1, 1.5.2): one fetch state machine per `MediaResourceKey`, shared by
/// every view that shows the resource.
///
/// A view subscribes with a `MediaRequest` and receives `MediaFetchState` values until it releases the
/// subscription. The first subscription starts the machine: the disk cache, then Fabric's own staged upload
/// (`OutgoingMediaReader`, MEDIA-10), then a download through `TransferSender` built by `MediaLocator` only
/// (C92), a hash check for encrypted attachments before anything is cached (C61), and a decode per display
/// size behind the `DecodeGate`. When the last subscription goes, a running download is cancelled after 2 s
/// (scrolling back within 2 s keeps it); decodes stay cached. Failures are distinct (`MediaFailure`) and each
/// carries its retry rule; at most five network attempts run per resource per hour of awake time, and a
/// network epoch re-arms what failed on the network (MEDIA-03).
///
/// Every fetch, decode and timer runs inside `run()`, which the composition root keeps running for the
/// account's lifetime; without it, subscriptions queue and nothing moves.
///
/// ```swift
/// let subscription = await repository.subscribe(request, for: consumer)
/// for await state in subscription.states { cell.show(state) }
/// await repository.release(subscription)
/// ```
package actor MediaRepository {
    /// What the repository talks to.
    let dependencies: MediaDependencies
    /// Awake time: the attempt budget and retry instants.
    let awake: OpenedClock
    /// Continuous time: the linger delay and the access flush.
    let continuous: OpenedClock
    /// The jobs `run()` executes.
    private let jobs: TrackedStream<RepositoryJob>
    /// Where jobs are submitted.
    let jobInput: TrackedStream<RepositoryJob>.Continuation
    /// The state machines.
    var records: [MediaResourceKey: FetchRecord] = [:]
    /// The endpoint family: the stored facts' generation, `.legacy` once an unknown server does not recognise the
    /// authenticated one.
    var generation: MediaEndpointGeneration
    /// The last value handed out for tokens and subscription IDs.
    private var counter: UInt64 = 0
    /// Previews fetched in this session, by URL, each with the instant it may be asked for again.
    var previews: [PreviewURL: KeptPreview] = [:]
    /// The asks waiting for a preview request on its way, by URL, so two rows showing one link make one request.
    var previewWaiters: [PreviewURL: [TrackedResumer<LinkPreviewOutcome, Never>]] = [:]

    /// How long a fetch nobody wants keeps running.
    static let lingerDelay = Duration.seconds(2)
    /// How often batched cache access order is written.
    static let flushInterval = Duration.seconds(30)

    /// The purges of the repository's decoded-image cache, which a memory layer beside it follows (R15).
    package nonisolated var decodedPurges: DecodedPurges {
        dependencies.decoded.purges
    }

    package init(_ dependencies: MediaDependencies) {
        self.dependencies = dependencies
        awake = OpenedClock.suspending(of: dependencies.time)
        continuous = OpenedClock.continuous(of: dependencies.time)
        generation = dependencies.generation
        /// The job queue `run()` reads and its feeding side.
        let jobPair = TrackedStream<RepositoryJob>.makeStream()
        jobs = jobPair.stream
        jobInput = jobPair.continuation
    }

    /// Runs every fetch, decode and timer until the calling task is cancelled, flushes the cache's access
    /// order every 30 s, and purges decoded images on `memoryPressure`. Every child is a tracked task of the
    /// time source's activity, so a manual clock sees the repository settle (backbone 3.7).
    package func run(memoryPressure: TrackedStream<MemoryPressure>) async {
        let decoded = dependencies.decoded
        await withTrackedDiscardingTaskGroup(in: dependencies.time.activity) { group in
            group.addTask("media.flush") { await self.flushPeriodically() }
            group.addTask("media.memoryPressure") {
                for await pressure in memoryPressure {
                    await decoded.purge(pressure)
                }
            }
            for await job in jobs {
                group.addTask("media.job") { await self.perform(job) }
            }
        }
    }

    /// Starts showing `request` for `consumer`; states arrive on the subscription until `release`.
    package func subscribe(_ request: MediaRequest, for consumer: MediaConsumer) -> MediaSubscription {
        let id = SubscriptionID(value: nextValue())
        let states = TrackedStream<MediaFetchState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var record = records[request.key] ?? FetchRecord()
        record.subscribers[id] = Subscriber(
            request: request, consumer: consumer, continuation: states.continuation, order: id.value)
        record.linger = .none
        if record.targets[request.target] == nil {
            record.targets[request.target] = .pending
        }
        records[request.key] = record
        advance(request.key)
        let opening: DownloadOpening?
        if case .running(let running) = records[request.key]?.phase {
            opening = running.opening
            opening?.promote(to: request.priority)
        } else {
            opening = nil
        }
        return MediaSubscription(id: id, request: request, states: states.stream, opening: opening)
    }

    /// `subscribe(_:for:)` for a view that may be replaced while the call is on its way: once `standing` has ended, the
    /// subscription counts for nothing and its states end at once; `release` of it does nothing.
    package func subscribe(_ request: MediaRequest, for consumer: MediaConsumer, while standing: SubscriptionStanding) -> MediaSubscription {
        guard standing.isCurrent else {
            let states = TrackedStream<MediaFetchState>.makeStream(bufferingPolicy: .bufferingNewest(1))
            states.continuation.finish()
            return MediaSubscription(id: SubscriptionID(value: nextValue()), request: request, states: states.stream, opening: nil)
        }
        return subscribe(request, for: consumer)
    }

    /// Ends a subscription. When nobody else wants the resource, a running download is cancelled after the
    /// linger delay.
    package func release(_ subscription: MediaSubscription) {
        let key = subscription.request.key
        guard var record = records[key], let removed = record.subscribers.removeValue(forKey: subscription.id) else {
            return
        }
        removed.continuation.finish()
        if !record.subscribers.values.contains(where: { $0.request.target == removed.request.target }) {
            record.targets[removed.request.target] = nil
        }
        guard record.interest == 0 else {
            // The views that stay may allow what the one that left did not: the record is looked at again.
            records[key] = record
            advance(key)
            return
        }
        switch record.phase {
        case .running:
            let token = FetchToken(value: nextValue())
            record.linger = .armed(token)
            records[key] = record
            jobInput.yield(.linger(key, token: token))
        case .idle, .cached:
            records[key] = nil
        case .failed, .deferred:
            records[key] = record
        }
    }

    /// The user asked for the bytes (opening a video, "Download", "Try again"): downloads past the automatic
    /// limits and re-arms any failure, within the hourly attempt budget.
    package func requestDownload(_ key: MediaResourceKey) {
        guard var record = records[key] else {
            return
        }
        record.approval = .given
        switch record.phase {
        case .failed, .deferred: record.phase = .idle
        case .running(let running): running.opening?.open()
        case .idle, .cached: break
        }
        record.targets = record.targets.mapValues { phase in
            if case .failed = phase { .pending } else { phase }
        }
        records[key] = record
        advance(key)
    }

    /// A network epoch (wake, path restored, interface change; ES 1.3.7): forgets every attempt budget and
    /// restarts what failed on the network, so images that failed overnight load after wake (MEDIA-03), and ends the
    /// pause of every link preview that failed for a reason that may pass, so the next ask asks the server.
    package func networkChanged() {
        let now = continuous.now
        for (url, kept) in previews where kept.outcome.mayPass {
            previews[url] = kept.expired(at: now)
        }
        for key in Array(records.keys) {
            guard var record = records[key] else {
                continue
            }
            record.budget.reset()
            switch record.phase {
            case .failed(_, .afterNetworkChange), .failed(_, .at), .deferred:
                record.phase = .idle
                record.retryToken = nil
            case .failed(_, .onUserAction), .idle, .running, .cached:
                break
            }
            records[key] = record
            advance(key)
        }
    }

    /// The resources the repository holds a state machine for.
    var recordKeys: [MediaResourceKey] {
        Array(records.keys)
    }

    /// Forgets where the bytes of `key` were (they were evicted): a running fetch is cancelled, cached bytes
    /// and decodes are dropped, and views that still want the resource fetch it again.
    func resetToIdle(_ key: MediaResourceKey) {
        guard var record = records[key] else {
            return
        }
        switch record.phase {
        case .running(let running): running.cancellation.trip()
        case .idle, .cached, .failed, .deferred: record.phase = .idle
        }
        record.targets = record.targets.mapValues { _ in .pending }
        records[key] = record
        advance(key)
    }

    /// The state machine's step: starts a fetch when one is wanted and allowed, starts decodes for cached
    /// bytes, and publishes the state to every subscriber.
    func advance(_ key: MediaResourceKey) {
        guard var record = records[key] else {
            return
        }
        switch record.phase {
        case .idle where record.interest > 0:
            startFetch(key, &record)
        case .failed(_, .at(let instant)) where record.interest > 0 && instant <= awake.now:
            startFetch(key, &record)
        case .failed(.awaitingUserAction, _) where record.interest > 0 && record.networkPermission == .allowed:
            // A fetch that waited for the person starts as soon as someone who may fetch it wants it: a row whose limit
            // rose, or a row allowed to fetch arriving after one that was not.
            Log.media.notice("a waiting original starts: a subscription that may fetch it arrived")
            record.phase = .idle
            startFetch(key, &record)
        case .failed(.awaitingUserAction(let shown), let retry) where record.interest > 0:
            // Still waiting for the person: the size shown is the one the views now know, whichever came first.
            if case .awaitingUser(let known) = record.networkPermission, known != shown {
                record.phase = .failed(.awaitingUserAction(known), retry)
            }
        case .cached(let media):
            startDecodes(media, &record)
        case .idle, .failed, .running, .deferred:
            break
        }
        records[key] = record
        publish(key)
    }

    /// Sends every subscriber of `key` its current state.
    func publish(_ key: MediaResourceKey) {
        guard let record = records[key] else {
            return
        }
        record.subscribers.values.forEach { $0.continuation.yield(record.state(for: $0.request.target)) }
    }

    /// Starts a fetch of `key`.
    private func startFetch(_ key: MediaResourceKey, _ record: inout FetchRecord) {
        if case .awaitingUser(let declared) = record.networkPermission {
            let room = key.sourceKind == .encrypted ? "encrypted" : "plain"
            let size = Self.describe(declared)
            let limit = record.demand.limitDescription
            Log.media.notice("a \(room, privacy: .public) original waits for the person (\(size, privacy: .public), \(limit, privacy: .public))")
        }
        let token = FetchToken(value: nextValue())
        let cancellation = CancellationSwitch()
        let priority = record.priority
        let opening = priority == .userInitiated ? nil : DownloadOpening()
        record.phase = .running(RunningFetch(token: token, cancellation: cancellation, opening: opening, stage: .queued(priority)))
        record.retryToken = nil
        jobInput.yield(
            .fetch(
                FetchOrder(
                    key: key, token: token, cancellation: cancellation, opening: opening, permission: record.networkPermission,
                    pool: CachePool(variant: key.variant, role: record.role), priority: priority,
                    generation: generation, bound: record.downloadBound)))
    }

    /// Starts the decode of every pending target of cached bytes; a file target is ready at once.
    private func startDecodes(_ media: CachedMedia, _ record: inout FetchRecord) {
        for (target, phase) in record.targets {
            guard case .pending = phase else {
                continue
            }
            switch target {
            case .file:
                record.targets[target] = .ready(.file(media))
            case .image(let pixels), .videoPoster(let pixels):
                let token = FetchToken(value: nextValue())
                record.targets[target] = .decoding(token)
                jobInput.yield(
                    .decode(DecodeOrder(media: media, target: target, pixels: pixels, role: record.role, priority: record.priority, token: token)))
            }
        }
    }

    /// A declared size as a log reads it: bytes, or why there are none.
    static func describe(_ declared: DeclaredByteCount) -> String {
        switch declared {
        case .valid(let count): "\(count.value) bytes declared"
        case .invalid: "an invalid size declared"
        case .absent: "no size declared"
        }
    }

    /// A fresh value for a token or a subscription.
    func nextValue() -> UInt64 {
        counter &+= 1
        return counter
    }

    /// The endpoint family downloads use now.
    package var endpointGeneration: MediaEndpointGeneration {
        generation
    }

    /// The account's stored server facts imply `derived` (C92, ES 1.2.5): a known generation replaces the current one,
    /// so a v1.11 server's `unrecognized` never sends a download to the legacy endpoints and a legacy-only server is
    /// asked there first; an unknown one keeps what the current one says, including `.legacy` learnt from an
    /// unrecognised authenticated read. Fetches already started keep the endpoints they were built with.
    package func useEndpointGeneration(_ derived: MediaEndpointGeneration) {
        switch derived {
        case .authenticated, .legacy: generation = derived
        case .unknown: break
        }
    }
}
