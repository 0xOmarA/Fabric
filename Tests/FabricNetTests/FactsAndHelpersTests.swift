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
    /// never on a timer.
    @Test func factsScheduleFollowsRoleAndAwakeTime() {
        // Arrange
        let cases: [ServerFactsTrigger] = [
            .ownershipAcquired, .wake(awakeSinceRefresh: .seconds(3_599)), .wake(awakeSinceRefresh: .seconds(3_600)),
            .periodic(awakeSinceRefresh: .seconds(21_600)),
        ]

        // Act
        let app = cases.map { ServerFactsSchedule.decide($0, role: .app) }
        let agent = cases.map { ServerFactsSchedule.decide($0, role: .agent) }

        // Assert
        #expect(app == [.refreshNow, .notDue, .refreshNow, .refreshNow])
        #expect(agent == [.refreshNow, .notDue, .refreshNow, .notDue])
    }

    /// A file above the known upload limit fails locally with `tooLarge` before any byte; an unknown limit lets
    /// the server decide (C91).
    @Test func uploadPreflightRefusesFilesAboveTheKnownLimit() {
        // Arrange
        let file = StagedFile(url: URL(filePath: "/staged/big.bin"), byteCount: 20_000_000)

        // Act
        let known = UploadPreflight.check(file, against: .known(MediaConfig(uploadSize: 10_000_000)))
        let unknown = UploadPreflight.check(file, against: .unknown(.notYetLoaded))

        // Assert
        #expect(known == .tooLarge(.rejected(.tooLarge, status: 413)))
        #expect(unknown == .fits)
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
}

/// The endpoint generation of merged values.
extension ServerFactValues {
    /// The media generation the versions imply.
    var mediaEndpointGeneration: MediaEndpointGeneration {
        MediaEndpointGeneration(versions: versions)
    }
}
