import FabricAPI
import FabricCore
import FabricNet
import Foundation
import Testing

/// Server facts, their schedule, the upload preflight and HTTP dates.
struct FactsAndHelpersTests {
    /// A refresh whose fetches fail (503, no path) or are refused keeps every known fact; only a fact never
    /// known becomes `confirmedAbsent` when the endpoint is not served (Law 8, STARTUP-10).
    @Test func failedFactsRefreshNeverOverwritesKnownValues() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: { request in
            let path = request.url.path()
            if path.hasSuffix("/versions") {
                return .respond(status: 503, headers: [:], body: [])
            }
            if path.hasSuffix("/capabilities") {
                return .fail(.cannotConnectToHost, .notStarted)
            }
            return .respond(status: 404, headers: ["Content-Type": "application/json"], body: Array(#"{"errcode":"M_UNRECOGNIZED"}"#.utf8))
        })
        let known = ServerFactValues(
            versions: .known(SupportedVersions(versions: ["v1.11"])), capabilities: .known(ServerCapabilities()),
            mediaConfig: .known(MediaConfig(uploadSize: 1_000)), authMetadata: .unknown(.notYetLoaded))

        // Act
        let update = await ServerFactsJob(sender: fixture.coordinator).refresh(account: fixture.account, previous: known, trace: .random())

        // Assert
        #expect(update.values.versions == known.versions)
        #expect(update.values.capabilities == known.capabilities)
        #expect(update.values.mediaConfig == known.mediaConfig)
        #expect(update.values.authMetadata == .confirmedAbsent)
        #expect(update.change == .changed)
    }

    /// A successful refresh replaces every fact and an identical one reports no change.
    @Test func successfulRefreshReplacesFactsAndRepeatIsUnchanged() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: { request in
            let path = request.url.path()
            let body: String =
                if path.hasSuffix("/versions") { #"{"versions":["v1.11","v1.12"]}"# }
                else if path.hasSuffix("/capabilities") { #"{"capabilities":{"m.change_password":{"enabled":true}}}"# }
                else if path.hasSuffix("/media/config") { #"{"m.upload.size":10485760}"# }
                else { #"{"issuer":"https:\/\/auth.fabric.test\/"}"# }
            return .respond(status: 200, headers: ["Content-Type": "application/json"], body: Array(body.utf8))
        })
        let job = ServerFactsJob(sender: fixture.coordinator)

        // Act
        let first = await job.refresh(account: fixture.account, previous: .neverFetched, trace: .random())
        let repeated = await job.refresh(account: fixture.account, previous: first.values, trace: .random())

        // Assert
        #expect(first.change == .changed)
        #expect(first.values.versions.map(\.versions) == .known(["v1.11", "v1.12"]))
        #expect(first.values.mediaConfig.map(\.uploadSize) == .known(10_485_760))
        #expect(first.values.mediaEndpointGeneration == .authenticated)
        #expect(repeated.change == .unchanged)
    }

    /// An account's facts refresh asks `/versions` with the account's token, so a server that enables features
    /// only for some users answers with this user's (versions.yaml:37-40).
    @Test func serverFactsRefreshSendsTheAccountTokenToVersions() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: Self.factsResponder)
        fixture.credentials.set(.token(AccessToken("T"), .initial, .member))

        // Act
        let update = await ServerFactsJob(sender: fixture.coordinator).refresh(
            account: fixture.account, previous: .neverFetched, trace: .random())
        let versions = fixture.transport.requests.filter { $0.url.path() == "/_matrix/client/versions" }

        // Assert
        #expect(update.values.versions.map(\.versions) == .known(["v1.11", "v1.12"]))
        #expect(versions.map(\.authorization) == [.bearer(AccessToken("T"))])
    }

    /// A guest account's facts refresh still reads `/versions`, without the guest's token: `getVersions` is an
    /// optional-token read that `guest_access.md` does not list, so the guest rule sends it as for someone who is not
    /// signed in (ES 1.2.7, 1.3.7) instead of refusing it or attaching the token.
    @Test func guestFactsRefreshSendsVersionsWithoutTheToken() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: Self.factsResponder)
        fixture.credentials.set(.token(AccessToken("guest-token"), .initial, .guest))

        // Act
        let update = await ServerFactsJob(sender: fixture.coordinator).refresh(
            account: fixture.account, previous: .neverFetched, trace: .random())
        let versions = fixture.transport.requests.filter { $0.url.path() == "/_matrix/client/versions" }

        // Assert
        #expect(update.values.versions.map(\.versions) == .known(["v1.11", "v1.12"]))
        #expect(versions.map(\.authorization) == [.none])
    }

    /// `/versions` in the anonymous scope, as discovery before sign-in reads it, carries no token even while an
    /// account holds one.
    @Test func anonymousVersionsReadCarriesNoToken() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: Self.factsResponder)
        fixture.credentials.set(.token(AccessToken("T"), .initial, .member))

        // Act
        let received = try await fixture.coordinator.read(
            GetVersions(), scope: .anonymous(fixture.homeserver), options: ReadOptions(base: fixture.options()))

        // Assert
        #expect(received.value.versions == ["v1.11", "v1.12"])
        #expect(fixture.transport.requests.map(\.authorization) == [.none])
    }

    /// While the account's token cannot be read (Keychain locked), `/versions` goes out at once without one
    /// instead of waiting for the unlock, as an optional-token read does.
    @Test func unreadableTokenSendsVersionsWithoutOneAtOnce() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: Self.factsResponder)
        fixture.credentials.set(.unavailable(.locked))

        // Act
        let received = try await fixture.coordinator.read(GetVersions(), scope: fixture.scope, options: ReadOptions(base: fixture.options()))

        // Assert
        #expect(received.value.versions == ["v1.11", "v1.12"])
        #expect(fixture.transport.requests.map(\.authorization) == [.none])
    }

    /// Answers the four facts documents with small valid bodies.
    private static let factsResponder: @Sendable (TransportRequest) -> ScriptedReply? = { request in
        let path = request.url.path()
        let body: String =
            if path.hasSuffix("/versions") { #"{"versions":["v1.11","v1.12"]}"# }
            else if path.hasSuffix("/capabilities") { #"{"capabilities":{}}"# }
            else if path.hasSuffix("/media/config") { #"{"m.upload.size":10485760}"# }
            else { #"{"issuer":"https:\/\/auth.fabric.test\/"}"# }
        return .respond(status: 200, headers: ["Content-Type": "application/json"], body: Array(body.utf8))
    }

    /// The schedule: acquisition always, wake after an hour of awake time, the app every six hours, the agent
    /// never on a timer, a due retry in both roles.
    @Test func factsScheduleFollowsRoleAndAwakeTime() {
        // Arrange
        let cases: [ServerFactsTrigger] = [
            .ownershipAcquired, .wake(awakeSinceRefresh: .seconds(3_599)), .wake(awakeSinceRefresh: .seconds(3_600)),
            .periodic(awakeSinceRefresh: .seconds(21_600)), .retryDue,
        ]

        // Act
        let app = cases.map { ServerFactsSchedule.decide($0, role: .app) }
        let agent = cases.map { ServerFactsSchedule.decide($0, role: .agent) }

        // Assert
        #expect(app == [.refreshNow, .notDue, .refreshNow, .refreshNow, .refreshNow])
        #expect(agent == [.refreshNow, .notDue, .refreshNow, .notDue, .refreshNow])
    }

    /// A refresh whose `/versions` read fails for a passing reason (no path, 503, 429, a timeout) while nothing is known
    /// of it awaits a retry; a refusal for good, a value known before, or a read answered settles.
    @Test(arguments: [
        (NetworkFailure.connectivity(.noPath), FactsSettlement.awaitingRetry), (.serverUnavailable(status: 503), .awaitingRetry),
        (.rateLimited(retryAfter: nil), .awaitingRetry), (.outcomeUnknown(.timedOutAfterSend), .awaitingRetry),
        (.rejected(.forbidden, status: 403), .settled), (.rejected(.unrecognized, status: 404), .settled),
    ])
    func aPassingFailureOfAnUnknownFactAwaitsARetry(failure: NetworkFailure, settlement: FactsSettlement) async throws {
        // Arrange
        let sender = FailingVersions(failure: failure)
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let known = ServerFactValues(
            versions: .known(SupportedVersions(versions: ["v1.11"])), capabilities: .confirmedAbsent,
            mediaConfig: .confirmedAbsent, authMetadata: .confirmedAbsent)

        // Act
        let fromNothing = await ServerFactsJob(sender: sender).refresh(account: account, previous: .neverFetched, trace: .random())
        let fromKnown = await ServerFactsJob(sender: sender).refresh(account: account, previous: known, trace: .random())

        // Assert
        #expect(fromNothing.settlement == settlement)
        #expect(fromKnown.settlement == .settled)
    }

    /// The three HTTP date formats parse to the same homeserver instant; malformed dates are refused.
    @Test func httpDatesParseInAllThreeFormats() {
        // Arrange
        let texts = ["Sun, 06 Nov 1994 08:49:37 GMT", "Sunday, 06-Nov-94 08:49:37 GMT", "Sun Nov  6 08:49:37 1994", "Sun, 31 Feb 1994 08:49:37 GMT", "yesterday"]

        // Act
        let parsed = texts.map(HTTPDate.parse)

        // Assert
        #expect(parsed == [
            ServerInstant(milliseconds: 784_111_777_000), ServerInstant(milliseconds: 784_111_777_000),
            ServerInstant(milliseconds: 784_111_777_000), nil, nil,
        ])
    }

    /// The server's time from a response's `Date` header: one date as it is; a proxy's date joined in front of the
    /// server's into one value (as Foundation hands a repeated field over) or given as a second field gives the later
    /// of the two; a garbled part beside a date leaves the date; a value with no date, or no field, gives none.
    @Test func dateHeaderGivesTheLatestDateItHolds() {
        // Arrange
        let early = "Fri, 13 Nov 2026 03:37:56 GMT"
        let late = "Fri, 13 Nov 2026 03:37:57 GMT"
        let lateInstant = HTTPDate.parse(late)
        let date = { (values: [String]) in ResponseHeaders(fields: values.map { ResponseHeaders.Field(name: "Date", value: $0) }) }
        let headers = [
            date([early]), date([early + ", " + late]), date([late + ", " + early]), date([early, late]), date(["proxy, " + late]),
            date(["not-a-date"]), ResponseHeaders(fields: [ResponseHeaders.Field(name: "date", value: late)]), ResponseHeaders(fields: []),
        ]

        // Act
        let read = headers.map(HTTPDate.serverDate(in:))

        // Assert
        #expect(read == [HTTPDate.parse(early), lateInstant, lateInstant, lateInstant, lateInstant, nil, lateInstant, nil])
        #expect(lateInstant != nil)
    }
}

/// The endpoint generation of merged values.
extension ServerFactValues {
    /// The media generation the versions imply.
    var mediaEndpointGeneration: MediaEndpointGeneration {
        MediaEndpointGeneration(versions: versions)
    }
}

/// A server whose `/versions` read fails with one failure and that does not serve the other facts (`M_UNRECOGNIZED`).
private struct FailingVersions: RequestSender {
    /// The failure of every `/versions` read.
    let failure: NetworkFailure

    /// Fails `/versions` with `failure`; anything else is not served.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard endpoint.target == "/_matrix/client/versions" else {
            throw .rejected(.unrecognized, status: 404)
        }
        throw failure
    }

    /// The same as `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}
