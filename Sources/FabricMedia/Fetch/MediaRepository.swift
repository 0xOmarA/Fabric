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
    let awake: MediaClock
    /// Continuous time: the linger delay and the access flush.
    let continuous: MediaClock
    /// The jobs `run()` executes.
    private let jobs: AsyncStream<RepositoryJob>
    /// Where jobs are submitted.
    private let jobInput: AsyncStream<RepositoryJob>.Continuation
    /// The state machines.
    private var records: [MediaResourceKey: FetchRecord] = [:]
    /// The endpoint family; becomes `.legacy` when an unknown server does not recognise the authenticated one.
    private var generation: MediaEndpointGeneration
    /// The last value handed out for tokens and subscription IDs.
    private var counter: UInt64 = 0
    /// Previews fetched in this session, by URL.
    var previews: [PreviewURL: LinkPreviewOutcome] = [:]

    /// How long a fetch nobody wants keeps running.
    static let lingerDelay = Duration.seconds(2)
    /// How often batched cache access order is written.
    static let flushInterval = Duration.seconds(30)

    /// A repository over `dependencies`.
    package init(_ dependencies: MediaDependencies) {
        self.dependencies = dependencies
        awake = MediaClock(dependencies.time.suspending)
        continuous = MediaClock(dependencies.time.continuous)
        generation = dependencies.generation
        (jobs, jobInput) = AsyncStream.makeStream(of: RepositoryJob.self)
    }

    /// Runs every fetch, decode and timer until the calling task is cancelled, flushes the cache's access
    /// order every 30 s, and purges decoded images on `memoryPressure`.
    package func run(memoryPressure: AsyncStream<MemoryPressure>) async {
        let decoded = dependencies.decoded
        await withDiscardingTaskGroup { group in
            group.addTask { await self.flushPeriodically() }
            group.addTask {
                for await pressure in memoryPressure {
                    await decoded.purge(pressure)
                }
            }
            for await job in jobs {
                group.addTask { await self.perform(job) }
            }
        }
    }

    /// Starts showing `request` for `consumer`; states arrive on the subscription until `release`.
    package func subscribe(_ request: MediaRequest, for consumer: MediaConsumer) -> MediaSubscription {
        let id = SubscriptionID(value: nextValue())
        let (states, continuation) = AsyncStream.makeStream(of: MediaFetchState.self, bufferingPolicy: .bufferingNewest(1))
        var record = records[request.key] ?? FetchRecord()
        record.subscribers[id] = Subscriber(request: request, consumer: consumer, continuation: continuation, order: id.value)
        record.linger = .none
        if record.targets[request.target] == nil {
            record.targets[request.target] = .pending
        }
        records[request.key] = record
        advance(request.key)
        return MediaSubscription(id: id, request: request, states: states)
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
            records[key] = record
            publish(key)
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
        case .idle, .running, .cached: break
        }
        record.targets = record.targets.mapValues { phase in
            if case .failed = phase { .pending } else { phase }
        }
        records[key] = record
        advance(key)
    }

    /// A network epoch (wake, path restored, interface change; ES 1.3.7): forgets every attempt budget and
    /// restarts what failed on the network, so images that failed overnight load after wake (MEDIA-03).
    package func networkChanged() {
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
        let token = FetchToken(value: nextValue())
        let cancellation = CancellationSwitch()
        record.phase = .running(RunningFetch(token: token, cancellation: cancellation, stage: .queued(record.priority)))
        record.retryToken = nil
        jobInput.yield(
            .fetch(
                FetchOrder(
                    key: key, token: token, cancellation: cancellation, permission: record.networkPermission,
                    pool: CachePool(variant: key.variant, role: record.role), priority: record.priority,
                    generation: generation)))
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
            case .image(let pixels):
                let token = FetchToken(value: nextValue())
                record.targets[target] = .decoding(token)
                jobInput.yield(
                    .decode(DecodeOrder(media: media, target: pixels, role: record.role, priority: record.priority, token: token)))
            }
        }
    }

    /// Records how far a running fetch got.
    func setStage(_ stage: FetchStage, of key: MediaResourceKey, token: FetchToken) {
        guard var record = records[key], case .running(var running) = record.phase, running.token == token else {
            return
        }
        running.stage = stage
        record.phase = .running(running)
        records[key] = record
        publish(key)
    }

    /// Counts a network attempt of a running fetch, or says when the budget allows one.
    func beginAttempt(of key: MediaResourceKey, token: FetchToken) -> AttemptGrant {
        guard var record = records[key], case .running(let running) = record.phase, running.token == token else {
            return .stale
        }
        let now = awake.now
        switch record.budget.admission(at: now) {
        case .now:
            record.budget.record(at: now)
            records[key] = record
            return .granted
        case .after(let instant):
            return .deferred(instant)
        }
    }

    /// Applies what a fetch produced.
    func finishFetch(_ key: MediaResourceKey, token: FetchToken, outcome: FetchOutcome) {
        guard var record = records[key], case .running(let running) = record.phase, running.token == token else {
            return
        }
        record.linger = .none
        switch outcome {
        case .cached(let media):
            record.phase = .cached(media)
            record.targets = record.targets.mapValues { _ in .pending }
        case .cancelled:
            record.phase = .idle
        case .awaitingUser(let declared):
            record.phase = .failed(.awaitingUserAction(declared), .onUserAction)
        case .deferred(let instant):
            record.phase = .deferred(instant)
            armTimer(key, at: instant, &record)
        case .network(.rejected(.unrecognized, _)) where generation == .unknown:
            generation = .legacy
            record.phase = .idle
        case .network(let failure):
            record.phase = failed(by: failure, record)
            if case .failed(_, .at(let instant)) = record.phase {
                armTimer(key, at: instant, &record)
            }
        case .failed(let failure):
            record.phase = failed(by: failure, record)
            if case .failed(_, .at(let instant)) = record.phase {
                armTimer(key, at: instant, &record)
            }
        }
        guard record.interest > 0 || !record.isDisposable else {
            records[key] = nil
            return
        }
        records[key] = record
        advance(key)
    }

    /// Applies what a decode produced.
    func finishDecode(_ order: DecodeOrder, outcome: DecodeOutcome) {
        let key = order.media.key
        let target = MediaTarget.image(order.target)
        guard var record = records[key], case .decoding(let token) = record.targets[target], token == order.token else {
            return
        }
        switch outcome {
        case .ready(let decoded):
            record.targets[target] = .ready(decoded)
        case .cancelled:
            record.targets[target] = .pending
        case .failed(.hashMismatch):
            record.phase = .failed(.hashMismatch, .onUserAction)
        case .failed(.storage(.io)):
            record.phase = .idle
            record.targets = record.targets.mapValues { _ in .pending }
        case .failed(let failure):
            record.targets[target] = .failed(failure, .onUserAction)
        }
        records[key] = record
        if case .cancelled = outcome {
            publish(key)
            return
        }
        advance(key)
    }

    /// A retry timer fired.
    func wakeFired(_ key: MediaResourceKey, token: FetchToken) {
        guard var record = records[key], record.retryToken == token else {
            return
        }
        record.retryToken = nil
        if case .deferred = record.phase {
            record.phase = .idle
        }
        records[key] = record
        advance(key)
    }

    /// The linger delay of a fetch nobody wanted passed: cancel it if still nobody wants it.
    func lingerFired(_ key: MediaResourceKey, token: FetchToken) {
        guard let record = records[key], record.linger == .armed(token), record.interest == 0,
            case .running(let running) = record.phase
        else {
            return
        }
        running.cancellation.trip()
    }

    /// The failed phase for `failure`, with its retry rule (ES 1.5.2).
    private func failed(by failure: MediaFailure, _ record: FetchRecord) -> FetchPhase {
        switch failure {
        case .storage, .notYetUploaded:
            .failed(failure, .at(record.budget.retryInstant(after: awake.now)))
        case .network, .tooLarge, .hashMismatch, .decryptionFailed, .unsupportedFormat, .tooManyPixels,
            .awaitingUserAction:
            .failed(failure, .onUserAction)
        }
    }

    /// The failed phase for a download failure, with its retry rule (ES 1.5.2).
    private func failed(by failure: NetworkFailure, _ record: FetchRecord) -> FetchPhase {
        switch failure {
        case .rejected(.tooLarge, _):
            .failed(.tooLarge, .onUserAction)
        case .rejected(.notYetUploaded, _):
            .failed(.notYetUploaded, .at(record.budget.retryInstant(after: awake.now)))
        case .rejected, .interactiveAuthRequired, .protocolViolation, .cancelled:
            .failed(.network(failure), .onUserAction)
        case .authentication, .connectivity(.noPath):
            .failed(.network(failure), .afterNetworkChange)
        case .connectivity, .outcomeUnknown, .serverUnavailable, .rateLimited:
            .failed(.network(failure), .at(record.budget.retryInstant(after: awake.now)))
        case .localFault:
            switch MediaStorageFailure.probe(dependencies.cache.directory) {
            case .full: .failed(.storage(.full), .at(record.budget.retryInstant(after: awake.now)))
            case .io: .failed(.network(failure), .onUserAction)
            }
        }
    }

    /// Arms the retry timer of `key` for `instant`.
    private func armTimer(_ key: MediaResourceKey, at instant: MediaInstant, _ record: inout FetchRecord) {
        let token = FetchToken(value: nextValue())
        record.retryToken = token
        jobInput.yield(.wake(key, at: instant, token: token))
    }

    /// A fresh value for a token or a subscription.
    private func nextValue() -> UInt64 {
        counter &+= 1
        return counter
    }

    /// The endpoint family downloads use now.
    package var endpointGeneration: MediaEndpointGeneration {
        generation
    }
}

/// What the repository talks to.
package struct MediaDependencies: Sendable {
    /// The account whose credentials downloads use.
    package let scope: RequestScope
    /// The account's homeserver, so media of other servers is attributed to their breakers.
    package let homeserver: ServerName
    /// The media endpoint family from the persisted server facts.
    package let generation: MediaEndpointGeneration
    /// Downloads (FabricNet's coordinator).
    package let transfers: any TransferSender
    /// The account's disk cache.
    package let cache: DiskMediaCache
    /// Decoded images.
    package let decoded: DecodedImageCache
    /// At most four decodes at once.
    package let gate: DecodeGate
    /// Fabric's own staged uploads (DC).
    package let outgoing: any OutgoingMediaReader
    /// Where decrypted files go.
    package let temporary: TemporaryPlaintextArea
    /// The clocks.
    package let time: TimeSource

    /// The dependencies of one account's repository.
    package init(
        scope: RequestScope, homeserver: ServerName, generation: MediaEndpointGeneration, transfers: any TransferSender,
        cache: DiskMediaCache, decoded: DecodedImageCache, gate: DecodeGate, outgoing: any OutgoingMediaReader,
        temporary: TemporaryPlaintextArea, time: TimeSource
    ) {
        self.scope = scope
        self.homeserver = homeserver
        self.generation = generation
        self.transfers = transfers
        self.cache = cache
        self.decoded = decoded
        self.gate = gate
        self.outgoing = outgoing
        self.temporary = temporary
        self.time = time
    }
}

/// One view's subscription to one resource.
package struct MediaSubscription: Sendable {
    /// Its identity.
    package let id: SubscriptionID
    /// What it asked for.
    package let request: MediaRequest
    /// The states, newest kept when the view falls behind; finishes on `release`.
    package let states: AsyncStream<MediaFetchState>
}

extension FetchRecord {
    /// Whether the record holds nothing worth keeping once nobody wants the resource: no failure whose
    /// retry rule must survive and no deferred budget.
    var isDisposable: Bool {
        switch phase {
        case .idle, .cached: true
        case .running, .failed, .deferred: false
        }
    }
}
