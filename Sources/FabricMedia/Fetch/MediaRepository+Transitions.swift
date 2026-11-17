internal import FabricAPI
internal import FabricCore
internal import FabricProtocol
import Foundation

/// How the repository's state machines move when its jobs report back: stages, attempts, fetch and decode
/// outcomes, timers, and the retry rule of every failure (ES 1.5.2).
extension MediaRepository {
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
        // The permission is read again just before the request: the subscriptions that wanted the bytes may have changed
        // since the fetch started (a row whose limit was lowered, or set to Never, asked again with its new limit).
        // Nobody wants it any more (the only subscription went before the request, as a follow the limit replaced does):
        // no request goes out; a view that comes back starts the fetch again under its own permission.
        guard record.interest > 0 else {
            Log.media.notice("a fetch nobody wants any more is dropped before its request")
            return .stale
        }
        if case .awaitingUser(let declared) = record.networkPermission {
            Log.media.notice("a picture's original waits for the person: its limit changed before the request (\(Self.describe(declared), privacy: .public))")
            return .awaitingUser(declared)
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
        case .network(.rateLimited(let wait)):
            /* The server asked to wait: the fetch is queued, not failed, until the time it named (the coordinator holds
               the request until then anyway), or the backoff's when it named none. */
            let instant = wait.map { awake.now.advanced(by: max($0, Self.shortestRateLimitWait)) } ?? record.budget.retryInstant(after: awake.now)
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

    /// Applies what a decode produced. A storage failure refetches only when the cache file is gone (evicted
    /// or deleted); otherwise the decode is retried at the next backoff instant, so a temporary area that
    /// cannot be written never makes the machine spin between the cache and the decoder.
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
        case .failed(.storage(let storage)):
            guard FileManager.default.fileExists(atPath: order.media.file.url.path(percentEncoded: false)) else {
                record.phase = .idle
                record.targets = record.targets.mapValues { _ in .pending }
                break
            }
            let instant = record.budget.retryInstant(after: awake.now)
            record.targets[target] = .failed(.storage(storage), .at(instant))
            armTimer(key, at: instant, &record)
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

    /// A retry timer fired: a deferred fetch may run, a failed fetch whose instant came runs if wanted, and
    /// decodes that failed on storage are tried again.
    func wakeFired(_ key: MediaResourceKey, token: FetchToken) {
        guard var record = records[key], record.retryToken == token else {
            return
        }
        record.retryToken = nil
        let now = awake.now
        switch record.phase {
        case .deferred:
            record.phase = .idle
        case .cached:
            record.targets = record.targets.mapValues { phase in
                guard case .failed(_, .at(let instant)) = phase, instant <= now else {
                    return phase
                }
                return .pending
            }
        case .idle, .running, .failed:
            break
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
    func failed(by failure: MediaFailure, _ record: FetchRecord) -> FetchPhase {
        switch failure {
        case .storage, .notYetUploaded:
            .failed(failure, .at(record.budget.retryInstant(after: awake.now)))
        case .network, .tooLarge, .hashMismatch, .decryptionFailed, .unsupportedFormat, .tooManyPixels,
            .awaitingUserAction, .largerThanAllowed:
            .failed(failure, .onUserAction)
        }
    }

    /// The failed phase for a download failure, with its retry rule (ES 1.5.2).
    func failed(by failure: NetworkFailure, _ record: FetchRecord) -> FetchPhase {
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

    /// The shortest wait after a 429, so a `Retry-After: 0` never turns into a hot loop (the coordinator's own minimum).
    static let shortestRateLimitWait = Duration.seconds(1)

    /// Arms the retry timer of `key` for `instant`.
    func armTimer(_ key: MediaResourceKey, at instant: ClockReading, _ record: inout FetchRecord) {
        let token = FetchToken(value: nextValue())
        record.retryToken = token
        jobInput.yield(.wake(key, at: instant, token: token))
    }
}
