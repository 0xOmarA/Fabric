import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNet
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Synchronization
import Testing

/// Agent access's directory reads in a process that does not own the account (agent access 2.4, 6.2), over a composed
/// host's production parts: `ProcessAccountSources`, `ProcessAccess`, `CredentialStore`, `RequestCoordinator` and an
/// in-process homeserver. The process is built as the agent builds its own (`AgentRuntimes`): a never-run runtime over
/// the host's environment, and an episode whose credential store, request coordinator and census are its own, so a read
/// finds a token only when the account's credentials were made readable in the episode's store.
@Suite(.scratchDirectory)
struct DirectoryReadsCompositionTests {
    /// Alice.
    private static let alice = try! UserId("@alice:fabric.test")
    /// Every profile request.
    private static let profile = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/profile/")
    /// Every public room search.
    private static let publicRooms = RequestPattern(.post, "/_matrix/client/v3/publicRooms")
    /// Every refresh request.
    private static let refresh = RequestPattern(.post, "/_matrix/client/v3/refresh")

    /// The episode is built and never run, so it owns nothing, as the agent's on-demand episode while the app owns the
    /// account: a public room search (`POST /publicRooms`, which needs the access token) and a profile read (whose token
    /// is optional) each reach the server once with the token the account's store holds, made readable for reads in the
    /// episode's own credential store (not the never-run runtime's), and answer what the server holds. A read that found
    /// no token there would wait for one until its deadline and answer `server_unreachable` (the search), or go out
    /// without one (the profile).
    @Test func nonOwnersReadsCarryTheTokenMadeReadableInTheEpisodesOwnStore() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "directory-own-store", HostSettleTests.manualApp)
        let process = try await NonOwningProcess.build(over: host)
        host.server.answerAlways(Self.profile, with: .response(.ok(["displayname": .string("Alice")])))
        host.server.answerAlways(Self.publicRooms, with: .response(.ok(["chunk": [], "total_room_count_estimate": 0])))
        let reads = try await ProcessAccountSources(access: process.access, migrations: .empty).directory(under: process.grant)
        let manual = try host.manual

        // Act
        let reading = manual.activity.root("test.directoryReads") { () async -> DirectoryAnswers in
            let rooms: Result<Int, ToolError>
            let profile: Result<ProfileLookup, ToolError>
            do throws(ToolError) {
                rooms = .success(try await reads.publicRooms(PublicRoomsQuery(search: "swift", server: nil, limit: 30, since: nil)).rooms.count)
            } catch {
                rooms = .failure(error)
            }
            do throws(ToolError) {
                profile = .success(try await reads.profile(of: Self.alice))
            } catch {
                profile = .failure(error)
            }
            return DirectoryAnswers(rooms: rooms, profile: profile)
        }
        await manual.settle()
        let searchCallers = host.server.exchanges(matching: Self.publicRooms).map(\.request.caller)
        let profileCallers = host.server.exchanges(matching: Self.profile).map(\.request.caller)
        await manual.advance(by: DirectoryReads.searchDeadline + DirectoryReads.lookupDeadline)
        let answers = await reading.value
        await host.settleAfterQuit()

        // Assert
        #expect(searchCallers == [.bearer(AccessToken("token-a"))])
        #expect(profileCallers == [.bearer(AccessToken("token-a"))])
        #expect(answers == DirectoryAnswers(rooms: .success(0), profile: .success(.found(UserText("Alice")))))
    }

    /// The same non-owning episode: the server rejects the token; the read never refreshes it (no `/refresh`, though the
    /// account holds a refresh token), waits for the owner's refresh, and answers the retryable `waiting_for_owner` once
    /// its 8-second deadline passes on the host's clock, not a moment before and never `server_unreachable`.
    @Test func nonOwnersRejectedTokenWaitsForTheOwnersRefreshUntilTheDeadline() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "directory-non-owner", HostSettleTests.manualApp)
        let process = try await NonOwningProcess.build(over: host)
        host.server.answerAlways(Self.profile, with: .response(.matrixError(status: 401, errcode: "M_UNKNOWN_TOKEN", message: "unknown token")))
        let reads = try await ProcessAccountSources(access: process.access, migrations: .empty).directory(under: process.grant)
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
        let waitingForTheOwner = await process.access.awaitsOwner(of: process.account)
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

/// A process that does not own Alice's account, built as the agent builds its own (`AgentRuntimes`): `ProcessAccess` over
/// a never-run runtime of the host's environment, switched to a built, never-run episode whose credential store, request
/// coordinator and census are its own; and a read grant of the account.
private struct NonOwningProcess {
    /// The process's access, the episode switched in.
    let access: ProcessAccess
    /// Alice's account, provisioned with access token `token-a` and refresh token `refresh-a`.
    let account: AccountKey
    /// A read grant of the account.
    let grant: AccessGrant

    /// The process over `host`, Alice's account provisioned in it.
    static func build(over host: ComposedHost) async throws -> NonOwningProcess {
        let environment = host.environment
        let initial = try ProcessRuntime(environment: environment.runtime, agentStatus: environment.agentStatus, logouts: environment.logouts)
        let episode = try ProcessRuntime(
            environment: Self.episodeEnvironment(of: environment, reaching: host.server), agentStatus: environment.agentStatus,
            logouts: environment.logouts)
        let access = ProcessAccess(initial: initial)
        await access.switchTo(ProcessAccess.Episode(runtime: episode))
        let user = try UserId("@alice:fabric.test")
        let account = try await HostProvisioner(environment: environment).provision(
            ProvisionRequest(
                user: user, device: try DeviceId("ALICEDEV"),
                tokens: IssuedTokens(
                    access: AccessToken("token-a"), refresh: .issued(RefreshToken("refresh-a")), lifetime: TokenLifetime(milliseconds: nil),
                    issuedAt: .unknown(.notReportedByServer)),
                homeserver: try HomeserverURL(validating: ComposedHost.homeserver), policy: try ProvisionedSharingPolicy(member: nil)))
        let grant = AccessGrant(client: SourcesWorld.client, account: account, user: user, scope: .read, consentedClasses: [], generation: 1, rooms: .everyRoom)
        return NonOwningProcess(access: access, account: account, grant: grant)
    }

    /// The host's environment with the parts the agent builds afresh for each episode (`AgentRuntimes.environment(of:)`)
    /// that a directory read goes through: a credential store, a request coordinator over it whose requests reach
    /// `server`, and a census. Every other part is the host's, the key custodian among them: the one provisioning
    /// published the sealing key in, so no Keychain read runs outside the host's tracked activity.
    private static func episodeEnvironment(of host: HostEnvironment, reaching server: MemoryHomeserver) -> RuntimeEnvironment {
        let base = host.runtime
        let credentials = CredentialStore(registry: base.registry)
        let census = ResourceCensus(activity: base.time.activity)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: HostEndpoints(registry: base.registry, choice: host.options.homeserver), credentials: credentials,
                transport: MemoryTransport(servers: ["hs.fabric.test": server]), time: base.time, spill: .accounts(base.paths), census: census))
        return RuntimeEnvironment(
            role: base.role, paths: base.paths, network: RuntimeNetwork(coordinator: coordinator), registry: base.registry, credentials: credentials,
            custodian: base.custodian, host: base.host, bindings: base.bindings,
            signals: base.signals, systemEvents: base.systemEvents, presenter: base.presenter, authorization: base.authorization, board: base.board,
            attention: base.attention, time: base.time, build: base.build, renderer: base.renderer, vocabulary: base.vocabulary,
            temporary: base.temporary, deliveredList: base.deliveredList, probe: base.probe, resources: census, registrations: base.registrations,
            activity: base.activity, safetyPasses: base.safetyPasses, migrations: base.migrations, boundaryYield: base.boundaryYield,
            accountSet: base.accountSet, creationRecoveries: base.creationRecoveries, syncJitter: base.syncJitter, machine: .clock(base.machine),
            process: base.process, salvageChunk: base.salvageChunk, serverClocks: base.serverClocks, grantPresence: base.grantPresence,
            freshness: base.freshness)
    }
}

/// What a public room search and a profile read answered.
private struct DirectoryAnswers: Equatable, Sendable {
    /// The rooms the search listed, or its failure.
    let rooms: Result<Int, ToolError>
    /// The profile lookup, or its failure.
    let profile: Result<ProfileLookup, ToolError>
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
