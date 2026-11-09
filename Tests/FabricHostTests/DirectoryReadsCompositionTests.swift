import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricRuntime
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Synchronization
import Testing

/// Agent access's directory reads in a process that does not own the account (agent access 2.4, 6.2), over a composed
/// host's production parts: `ProcessAccountSources`, `ProcessAccess`, the episode's own `CredentialStore` and
/// `RequestCoordinator`, and an in-process homeserver.
@Suite(.scratchDirectory)
struct DirectoryReadsCompositionTests {
    /// Alice.
    private static let alice = try! UserId("@alice:fabric.test")
    /// Every profile request.
    private static let profile = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/profile/")
    /// Every refresh request.
    private static let refresh = RequestPattern(.post, "/_matrix/client/v3/refresh")

    /// The episode is built and never run, so it owns nothing, as the agent's on-demand episode while the app owns the
    /// account: a profile read reaches the server with the token the account's store holds, made readable for reads in
    /// the episode's own credential store. The server rejects the token; the read never refreshes it (no `/refresh`,
    /// though the account holds a refresh token), waits for the owner's refresh, and answers the retryable
    /// `waiting_for_owner` once its 8-second deadline passes on the host's clock, not a moment before and never
    /// `server_unreachable`.
    @Test func nonOwnersRejectedTokenWaitsForTheOwnersRefreshUntilTheDeadline() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "directory-non-owner", HostSettleTests.manualApp)
        let runtime = try ProcessRuntime(environment: host.environment.runtime, agentStatus: host.environment.agentStatus, logouts: host.environment.logouts)
        let access = ProcessAccess(initial: runtime)
        await access.switchTo(ProcessAccess.Episode(runtime: runtime))
        let account = try await HostProvisioner(environment: host.environment).provision(
            ProvisionRequest(
                user: Self.alice, device: try DeviceId("ALICEDEV"),
                tokens: IssuedTokens(
                    access: AccessToken("token-a"), refresh: .issued(RefreshToken("refresh-a")), lifetime: TokenLifetime(milliseconds: nil),
                    issuedAt: .unknown(.notReportedByServer)),
                homeserver: try HomeserverURL(validating: ComposedHost.homeserver), policy: try ProvisionedSharingPolicy(member: nil)))
        host.server.answerAlways(Self.profile, with: .response(.matrixError(status: 401, errcode: "M_UNKNOWN_TOKEN", message: "unknown token")))
        let grant = AccessGrant(
            client: SourcesWorld.client, account: account, user: Self.alice, scope: .read, consentedClasses: [], generation: 1, rooms: .everyRoom)
        let reads = try await ProcessAccountSources(access: access, migrations: .empty).directory(under: grant)
        let manual = try host.manual
        let ended = ReadEnded()

        // Act
        let read = manual.activity.root("test.directoryRead") { () async -> Result<ProfileLookup, ToolError> in
            defer { ended.mark() }
            do throws(ToolError) {
                return .success(try await reads.profile(of: Self.alice))
            } catch {
                return .failure(error)
            }
        }
        await manual.settle()
        await manual.advance(by: DirectoryReads.lookupDeadline - .milliseconds(1))
        let endedBeforeTheDeadline = ended.happened
        let profileRequests = host.server.count(matching: Self.profile)
        let refreshRequests = host.server.count(matching: Self.refresh)
        let waitingForTheOwner = await access.awaitsOwner(of: account)
        await manual.advance(by: .milliseconds(1))
        let answer = await read.value
        await host.settleAfterQuit()

        // Assert
        #expect(!endedBeforeTheDeadline)
        #expect(profileRequests == 1)
        #expect(refreshRequests == 0)
        #expect(waitingForTheOwner)
        #expect(answer == .failure(.waitingForOwner))
    }
}

/// Whether a read the test started has ended.
private final class ReadEnded: Sendable {
    /// Whether it ended.
    private let ended = Mutex(false)

    /// Whether it ended.
    var happened: Bool {
        ended.withLock { $0 }
    }

    /// It ended.
    func mark() {
        ended.withLock { $0 = true }
    }
}
