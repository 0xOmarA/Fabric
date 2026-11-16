import FabricAPI
import FabricCore
import Foundation
import Synchronization

/// A request sender in front of the real coordinator that runs a test's action at an exact point of a Fabric
/// operation: before a chosen request leaves, or after the server answered it (with a response or a definitive
/// rejection such as a 404), optionally losing the answer the way a dropped connection does (`outcomeUnknown`). It also records every request, so a test can count what an
/// operation sent.
///
/// Each hook fires once, for the first request that matches it; the request the hook belongs to waits for the
/// action to finish, so "the other device resets between steps 7 and 9" is an ordering, never a sleep.
final class InterleavingSender: RequestSender {
    /// The real sender.
    private let upstream: any RequestSender
    /// The armed hooks and the recorded requests.
    private let state = Mutex(InterleavingState())

    /// A sender forwarding to `upstream`.
    init(upstream: any RequestSender) {
        self.upstream = upstream
    }

    /// Runs `action` before the first request matching `match` is sent.
    func before(_ match: RequestMatch, _ action: @escaping @Sendable () async throws -> Void) {
        state.withLock { $0.hooks.append(InterleavingHook(match: match, timing: .before, action: action)) }
    }

    /// Runs `action` after the server answered the first request matching `match`, then hands the answer on.
    func after(_ match: RequestMatch, _ action: @escaping @Sendable () async throws -> Void) {
        state.withLock { $0.hooks.append(InterleavingHook(match: match, timing: .after, action: action)) }
    }

    /// Runs `action` after the server answered the first request matching `match`, then loses the answer.
    func afterLosingResponse(_ match: RequestMatch, _ action: @escaping @Sendable () async throws -> Void) {
        state.withLock { $0.hooks.append(InterleavingHook(match: match, timing: .afterLosingResponse, action: action)) }
    }

    /// Runs `action` after the server answered every request from now on (an observer of each step's effect).
    func afterEvery(_ action: @escaping @Sendable (SentRequest) async throws -> Void) {
        state.withLock { $0.observer = action }
    }

    /// Lets the next `skip` requests of `endpoint` through, then answers the `count` after them with the last answer the
    /// server gave to one before this call, without forwarding them: a worker or cache behind the server that has not
    /// caught up with a write. Nothing is armed when no such answer was given yet.
    func answerWithEarlier<E: Endpoint>(_ endpoint: E.Type, times count: Int, after skip: Int = 0) {
        let key = ObjectIdentifier(endpoint)
        state.withLock { state in
            guard let answer = state.answers[key] else {
                return
            }
            state.stale[key] = StaleAnswers(answer: answer, skip: skip, count: count)
        }
    }

    /// The last answer the server gave to a request of `endpoint`, to serve later with `answer(_:with:times:after:)`.
    func lastAnswer<E: Endpoint>(_ endpoint: E.Type) -> EarlierAnswer? {
        state.withLock { $0.answers[ObjectIdentifier(endpoint)].map(EarlierAnswer.init) }
    }

    /// Lets the next `skip` requests of `endpoint` through, then answers the `count` after them with `earlier`, without
    /// forwarding them.
    func answer<E: Endpoint>(_ endpoint: E.Type, with earlier: EarlierAnswer, times count: Int, after skip: Int = 0) {
        state.withLock { $0.stale[ObjectIdentifier(endpoint)] = StaleAnswers(answer: earlier.answer, skip: skip, count: count) }
    }

    /// The requests answered with an earlier answer, by their index in `requests`.
    var servedEarlier: [Int] {
        state.withLock { $0.servedEarlier }
    }

    /// Stops observing.
    func stopObserving() {
        state.withLock { $0.observer = nil }
    }

    /// Every request so far: its operation and target.
    var requests: [SentRequest] {
        state.withLock { $0.sent }
    }

    /// The failures of hook actions so far, which a test asserts are none.
    var hookFailures: [String] {
        state.withLock { $0.failures }
    }

    /// Records, runs the hooks of, and forwards one request.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let request = SentRequest(operation: E.operation, target: endpoint.target)
        let hook = state.withLock { state -> InterleavingHook? in
            state.sent.append(request)
            guard let index = state.hooks.firstIndex(where: { $0.match.matches(request) }) else {
                return nil
            }
            return state.hooks.remove(at: index)
        }
        if let hook, case .before = hook.timing {
            await run(hook)
        }
        let endpointKey = ObjectIdentifier(E.self)
        let earlier = state.withLock { state -> Received<E.Response>? in
            guard var stale = state.stale[endpointKey], stale.count > 0, let answer = stale.answer as? Received<E.Response> else {
                return nil
            }
            guard stale.skip == 0 else {
                stale.skip -= 1
                state.stale[endpointKey] = stale
                return nil
            }
            stale.count -= 1
            state.stale[endpointKey] = stale
            return answer
        }
        if let earlier {
            state.withLock { $0.servedEarlier.append($0.sent.count - 1) }
            return earlier
        }
        let received: Received<E.Response>
        do {
            received = try await upstream.send(endpoint, scope: scope, options: options)
        } catch .rejected(let kind, let status) {
            try await answered(rejection: .rejected(kind, status: status), hook: hook)
        }
        state.withLock { $0.answers[endpointKey] = received }
        if let observer = state.withLock({ $0.observer }) {
            do {
                try await observer(request)
            } catch {
                state.withLock { $0.failures.append(String(describing: error)) }
            }
        }
        guard let hook else {
            return received
        }
        switch hook.timing {
        case .before:
            return received
        case .after:
            await run(hook)
            return received
        case .afterLosingResponse:
            await run(hook)
            throw .outcomeUnknown(.connectionLostAfterSend)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// The server answered with a definitive rejection (a 404 for a document nobody wrote yet is an answer too): an
    /// `after` hook runs before the rejection is handed on, an `afterLosingResponse` hook runs and the answer is lost.
    private func answered(rejection: NetworkFailure, hook: InterleavingHook?) async throws(NetworkFailure) -> Never {
        guard let hook else {
            throw rejection
        }
        switch hook.timing {
        case .before:
            throw rejection
        case .after:
            await run(hook)
            throw rejection
        case .afterLosingResponse:
            await run(hook)
            throw .outcomeUnknown(.connectionLostAfterSend)
        }
    }

    /// Runs a hook's action; a failing action is recorded, never swallowed silently.
    private func run(_ hook: InterleavingHook) async {
        do {
            try await hook.action()
        } catch {
            state.withLock { $0.failures.append(String(describing: error)) }
        }
    }
}

/// Which requests a hook belongs to.
struct RequestMatch: Sendable {
    /// The operation.
    let operation: OperationID
    /// A fragment the request target must contain (an account-data type), or empty for any target.
    let targetContains: String

    /// A match of `operation` whose target contains `fragment`.
    init(_ operation: OperationID, targetContains fragment: String = "") {
        self.operation = operation
        targetContains = fragment
    }

    /// Whether `request` matches.
    func matches(_ request: SentRequest) -> Bool {
        request.operation == operation && (targetContains.isEmpty || request.target.contains(targetContains))
    }
}

/// One request Fabric sent.
struct SentRequest: Sendable, Equatable {
    /// The operation.
    let operation: OperationID
    /// The request target (path and query).
    let target: String
}

/// When a hook runs.
private enum HookTiming: Sendable {
    /// Before the request.
    case before
    /// After the answer, which is handed on.
    case after
    /// After the answer, which is lost.
    case afterLosingResponse
}

/// One armed hook.
private struct InterleavingHook: Sendable {
    /// Its request.
    let match: RequestMatch
    /// When it runs.
    let timing: HookTiming
    /// What it runs.
    let action: @Sendable () async throws -> Void
}

/// The sender's state.
private struct InterleavingState {
    /// Armed hooks in arming order.
    var hooks: [InterleavingHook] = []
    /// Every request sent.
    var sent: [SentRequest] = []
    /// Failures of hook actions.
    var failures: [String] = []
    /// The observer of every answered request.
    var observer: (@Sendable (SentRequest) async throws -> Void)?
    /// The last answer the server gave per endpoint type.
    var answers: [ObjectIdentifier: any Sendable] = [:]
    /// The indices in `sent` of the requests answered with an earlier answer.
    var servedEarlier: [Int] = []
    /// Per endpoint type, the earlier answer armed and how many requests it still answers.
    var stale: [ObjectIdentifier: StaleAnswers] = [:]
}

/// An answer the server gave earlier, kept to serve again.
struct EarlierAnswer: Sendable {
    /// The answer.
    let answer: any Sendable
}

/// An earlier answer armed for an operation's next requests.
private struct StaleAnswers {
    /// The answer, fixed when it was armed.
    let answer: any Sendable
    /// Requests still let through first.
    var skip: Int
    /// Requests still to be answered with it.
    var count: Int
}
