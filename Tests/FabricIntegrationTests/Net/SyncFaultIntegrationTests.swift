import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestDoubles
import FabricTestHarness
import Foundation
import Testing

/// The sync loop's view of a hostile path (C52): every fault reaches it as one typed outcome that the central
/// policy retries, never as an end of the loop.
struct SyncFaultIntegrationTests {
    /// The proxy answers three consecutive long polls with a 503, an HTML 429 and a 200 whose body is not
    /// JSON: the coordinator reports `serverUnavailable(503)`, `rateLimited(1 s)` (pausing the next poll for
    /// that second) and a body the sync engine cannot parse; the policy retries each; the fourth poll returns
    /// the message alice sent meanwhile.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func errorSequence503HtmlRateLimitMalformedJsonKeepsSyncing() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-errors")) { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Errors")
            let since = try await EpochIntegrationTests.initialSync(fixture)
            let sync = ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present)
            let faults: [ProxyFault] = [
                .replace(ReplacementResponse(status: 503, body: .text("<html>503 Service Unavailable</html>"), contentType: "text/html"), forward: .never),
                .replace(ReplacementResponse(status: 429, body: .text("<html>Too Many Requests</html>"), contentType: "text/html", headers: ["Retry-After": "1"]), forward: .never),
                .replace(ReplacementResponse(status: 200, body: .text(#"{"next_batch": "s1", "rooms": {"join": "#), contentType: "application/json"), forward: .never),
            ]
            var outcomes: [SyncPollOutcome] = []

            // Act
            for fault in faults {
                try await fixture.proxy.addRule(sync, fault, times: 1)
                outcomes.append(await Self.poll(fixture, since: since))
                try await fixture.advance(by: .seconds(2), step: .milliseconds(100))
            }
            let eventId = try await fixture.sendText("after the faults", to: room)
            let final = await Self.poll(fixture, since: since)
            let decisions = outcomes.compactMap(\.failureClass).map {
                RetryPolicy.decide($0, profile: .mustSucceed, attempt: .first, idempotency: .idempotent, jitter: .none)
            }

            // Assert
            #expect(outcomes.map(\.name) == ["serverUnavailable.503", "rateLimited", "unparseableBody"])
            #expect(outcomes[1] == .failed(.rateLimited(retryAfter: .seconds(1))))
            #expect(decisions == [.retry(after: .seconds(2)), .retry(after: .seconds(1)), .retry(after: .seconds(2))])
            guard case .applied(let body) = final else {
                Issue.record("the poll after the faults did not apply: \(final)")
                return
            }
            #expect(body.contains(eventId))
        }
    }

    /// One long poll as the sync engine would treat it: a typed failure, a body it cannot parse (a protocol
    /// violation for the policy), or an applied body.
    static func poll(_ fixture: NetFixture, since: SyncToken) async -> SyncPollOutcome {
        let answer = await netOutcome { () throws(NetworkFailure) in
            try await fixture.coordinator.send(
                Sync(since: since, serverTimeout: .zero, profile: .longPoll(serverTimeout: .zero, attempt: 0)), scope: fixture.scope,
                options: fixture.options())
        }
        switch answer {
        case .failure(let failure):
            return .failed(failure)
        case .success(let received):
            guard (try? nextBatch(of: received.value)) != nil, case .memory(let bytes) = received.value.body else {
                return .unparseable
            }
            return .applied(String(decoding: bytes, as: UTF8.self))
        }
    }
}

/// What one poll gave the sync engine.
enum SyncPollOutcome: Sendable, Equatable {
    /// A classified failure.
    case failed(NetworkFailure)
    /// A 2xx body that is not a sync response.
    case unparseable
    /// A sync response, as text.
    case applied(String)

    /// A short name for the sequence assertion.
    var name: String {
        switch self {
        case .failed(let failure): failure.logName
        case .unparseable: "unparseableBody"
        case .applied: "applied"
        }
    }

    /// The policy key of the outcome (an unparseable body is a protocol violation).
    var failureClass: FailureClass? {
        switch self {
        case .failed(let failure): failure.failureClass
        case .unparseable: .protocolViolation
        case .applied: nil
        }
    }
}
