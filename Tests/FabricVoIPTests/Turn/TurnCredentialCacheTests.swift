import FabricAPI
import FabricCore
import FabricJSON
import FabricTestTime
import FabricVoIP
import Synchronization
import Testing

/// ICE URI validation and the TURN credential cache (ES 1.6.4, V8).
@Suite struct TurnCredentialCacheTests {
    /// Each URI is validated alone: the four schemes with a host and an optional port 1 to 65535 pass, a
    /// `transport` query is kept on TURN and stripped from STUN, and everything else is refused.
    @Test(arguments: [
        URICase(text: "stun:stun.example.org", outcome: .accepted("stun:stun.example.org")),
        URICase(text: "STUNS:Stun.Example.org:5349", outcome: .accepted("stuns:stun.example.org:5349")),
        URICase(text: "stun:192.0.2.1:3478?transport=udp", outcome: .accepted("stun:192.0.2.1:3478")),
        URICase(text: "turn:[2001:db8::1]:3478?transport=tcp", outcome: .accepted("turn:[2001:db8::1]:3478?transport=tcp")),
        URICase(text: "turns:turn.example.org?transport=UDP", outcome: .accepted("turns:turn.example.org?transport=udp")),
        URICase(text: "http://turn.example.org", outcome: .rejected(.unsupportedScheme)),
        URICase(text: "turn://turn.example.org", outcome: .rejected(.authorityForm)),
        URICase(text: "turn:user@turn.example.org", outcome: .rejected(.malformedHost)),
        URICase(text: "turn:", outcome: .rejected(.malformedHost)),
        URICase(text: "turn:turn.example.org:0", outcome: .rejected(.invalidPort)),
        URICase(text: "turn:turn.example.org:65536", outcome: .rejected(.invalidPort)),
        URICase(text: "turn:turn.example.org?transport=sctp", outcome: .rejected(.unsupportedQuery)),
        URICase(text: "turn:turn.example.org?foo=bar", outcome: .rejected(.unsupportedQuery)),
    ])
    func eachUriIsValidatedAlone(_ example: URICase) {
        // Arrange
        let text = example.text

        // Act
        let outcome: URIOutcome
        do {
            outcome = .accepted(try IceServerURI(validating: text).description)
        } catch {
            outcome = .rejected(error)
        }

        // Assert
        #expect(outcome == example.outcome)
    }

    /// An invalid URI in the response is dropped and the rest form the servers: STUN without credentials and
    /// TURN with the response's credentials.
    @Test func invalidUriIsDroppedAndTheRestAreKept() async {
        // Arrange
        let sender = ScriptedTurnServer(answers: [.servers(uris: ["turn://bad", "turn:192.0.2.1:3478?transport=udp", "stun:192.0.2.1:3478?transport=udp"], ttl: 600)])
        let cache = TurnCredentialCache(sender: sender, account: TurnFixture.account, time: TurnFixture.time(ManualClock()))

        // Act
        let servers = await cache.iceServers()
        let state = await cache.state

        // Assert
        #expect(servers.map { $0.uris.map(\.description) } == [["stun:192.0.2.1:3478"], ["turn:192.0.2.1:3478?transport=udp"]])
        #expect(servers.map(\.credential) == [.none, .turn(IceCredential(username: "1700000000:@alice:fabric.test", password: Passphrase("secret")))])
        guard case .servers(let configuration) = state else {
            Issue.record("expected servers, got \(state)")
            return
        }
        #expect(configuration.dropped == [.authorityForm])
    }

    /// The entry is fetched again once it is half its `ttl` old, not before.
    @Test func entryIsFetchedAgainAfterHalfItsTtl() async {
        // Arrange
        let clock = ManualClock()
        let sender = ScriptedTurnServer(answers: [.servers(uris: ["turn:192.0.2.1"], ttl: 600), .servers(uris: ["turn:192.0.2.2"], ttl: 600)])
        let cache = TurnCredentialCache(sender: sender, account: TurnFixture.account, time: TurnFixture.time(clock))
        _ = await cache.iceServers()

        // Act
        await clock.advance(by: .seconds(299))
        let early = await cache.iceServers()
        await clock.advance(by: .seconds(1))
        let refreshed = await cache.iceServers()

        // Assert
        #expect(sender.requests == 2)
        #expect(early.first?.uris.map(\.description) == ["turn:192.0.2.1"])
        #expect(refreshed.first?.uris.map(\.description) == ["turn:192.0.2.2"])
    }

    /// A 404 is a confirmed absence: no servers and no request for 6 hours, then one recheck.
    @Test func notFoundIsConfirmedAbsentAndRecheckedAfterSixHours() async {
        // Arrange
        let clock = ManualClock()
        let sender = ScriptedTurnServer(answers: [.failure(.rejected(.notFound, status: 404)), .servers(uris: ["turn:192.0.2.1"], ttl: 600)])
        let cache = TurnCredentialCache(sender: sender, account: TurnFixture.account, time: TurnFixture.time(clock))

        // Act
        let absent = await cache.iceServers()
        await cache.ringArrived()
        await clock.advance(by: .seconds(6 * 3_600 - 1))
        let stillAbsent = await cache.iceServers()
        let stateBefore = await cache.state
        await clock.advance(by: .seconds(1))
        let found = await cache.iceServers()

        // Assert
        #expect(absent.isEmpty)
        #expect(stillAbsent.isEmpty)
        #expect(stateBefore == .confirmedAbsent)
        #expect(found.map { $0.uris.map(\.description) } == [["turn:192.0.2.1"]])
        #expect(sender.requests == 2)
    }

    /// A failed refresh keeps credentials that are still within their `ttl`, and yields none once they
    /// expired.
    @Test func failedRefreshKeepsCredentialsOnlyWithinTheirTtl() async {
        // Arrange
        let clock = ManualClock()
        let sender = ScriptedTurnServer(answers: [
            .servers(uris: ["turn:192.0.2.1"], ttl: 600), .failure(.serverUnavailable(status: 503)),
            .failure(.connectivity(.noPath)),
        ])
        let cache = TurnCredentialCache(sender: sender, account: TurnFixture.account, time: TurnFixture.time(clock))
        _ = await cache.iceServers()

        // Act
        await clock.advance(by: .seconds(400))
        let kept = await cache.iceServers()
        await clock.advance(by: .seconds(200))
        let expired = await cache.iceServers()

        // Assert
        #expect(kept.map { $0.uris.map(\.description) } == [["turn:192.0.2.1"]])
        #expect(expired.isEmpty)
        #expect(sender.requests == 3)
    }
}

/// One URI validation example.
struct URICase: Sendable, CustomTestStringConvertible {
    /// The URI text.
    let text: String
    /// What validation yields.
    let outcome: URIOutcome

    /// The text.
    var testDescription: String { text }
}

/// What validating one URI yields.
enum URIOutcome: Sendable, Equatable {
    /// Accepted, written as WebRTC receives it.
    case accepted(String)
    /// Refused.
    case rejected(IceURIRejection)
}

/// Shared values of the cache tests.
enum TurnFixture {
    /// The account.
    static var account: AccountKey {
        guard let key = try? AccountKey("0123456789abcdef0123456789abcdef") else {
            preconditionFailure("the test account key is valid")
        }
        return key
    }

    /// A time source over `clock`, counting the clock's tracked tasks.
    static func time(_ clock: ManualClock) -> TimeSource {
        TimeSource(continuous: clock, suspending: clock, activity: clock.activity)
    }
}

/// A homeserver that answers `/voip/turnServer` from a script, one answer per request.
final class ScriptedTurnServer: RequestSender {
    /// One scripted answer.
    enum Answer: Sendable {
        /// A 200 with these URIs and this `ttl` in seconds.
        case servers(uris: [String], ttl: Int64)
        /// A failure.
        case failure(NetworkFailure)
    }

    /// The arrival instant every answer carries: a manual clock's reading, never the real clock's. The cache times
    /// its entries on its own clock and never reads it.
    private static let receivedAt = ManualTimeSource().continuous.continuousInstant
    /// The remaining answers and the request count.
    private let state: Mutex<ScriptState>

    /// A server answering with `answers` in order.
    init(answers: [Answer]) {
        state = Mutex(ScriptState(answers: answers, requests: 0))
    }

    /// How many requests were made.
    var requests: Int {
        state.withLock { $0.requests }
    }

    /// Answers the next scripted response.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let answer = state.withLock { state -> Answer? in
            state.requests += 1
            return state.answers.isEmpty ? nil : state.answers.removeFirst()
        }
        switch answer {
        case .servers(let uris, let ttl):
            let body: JSONValue = [
                "username": "1700000000:@alice:fabric.test", "password": "secret", "ttl": .number(JSONNumber(ttl)),
                "uris": .array(uris.map(JSONValue.string)),
            ]
            do throws(ResponseDecodingError) {
                let value = try E.decode(HTTPResponse(status: 200, body: .memory(body.encoded())))
                return Received(
                    value: value, receivedAt: Self.receivedAt, serverDate: .unknown(.notReportedByServer),
                    trace: RequestTrace(id: options.trace, attempt: 1))
            } catch {
                throw .protocolViolation(error)
            }
        case .failure(let failure):
            throw failure
        case .none:
            throw .localFault(.unclassifiedTransportOutcome)
        }
    }

    /// The same answer path.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// The script's state.
private struct ScriptState: Sendable {
    /// Answers not yet given.
    var answers: [ScriptedTurnServer.Answer]
    /// Requests made.
    var requests: Int
}
