import FabricCore
import FabricNet
import FabricTestHarness
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// Self-tests of the scenario fixtures' server and network feed (ES 1.13.1): a scenario that sent another tenant's
/// token through its listener fails at its end however its body ended, one that kept to its own tokens passes, a
/// scenario that must not share gets a server of its own, and the network feed returns only once the follow loop
/// applied the observation it sent.
struct ScenarioServerTests {
    /// A scenario whose body passed fails at its end with the number of requests its listener refused for carrying the
    /// token of a user another tenant of the shared server registered.
    @Test func scenarioWhoseListenerRefusedAnotherTenantsTokenFailsAtItsEnd() async throws {
        // Arrange
        let theirs = try await ServerFarm.shared.tenant()
        let theirProxy = try await theirs.proxy(clock: .virtual)
        let bob = try await theirs.registerUser(prefix: "bob")
        let whoami = RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami")

        // Act
        let ended: ScenarioServerFailure?
        do {
            _ = try await ScenarioServer.with(.standard, proxyClock: .virtual) { _, proxy in
                try await HarnessHTTP(baseURL: proxy.url).send(whoami, bearer: bob.accessToken).status
            }
            ended = nil
        } catch let failure as ScenarioServerFailure {
            ended = failure
        }
        await theirProxy.stop()

        // Assert
        #expect(ended == .foreignTokens(1))
    }

    /// A scenario whose requests carried only its own users' tokens ends with its body's value.
    @Test func scenarioThatKeptToItsOwnTokensEndsWithItsBodysValue() async throws {
        // Arrange
        let whoami = RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami")

        // Act
        let status = try await ScenarioServer.with(.standard, proxyClock: .virtual) { server, proxy in
            let alice = try await server.registerUser(prefix: "alice")
            return try await HarnessHTTP(baseURL: proxy.url).send(whoami, bearer: alice.accessToken).status
        }

        // Assert
        #expect(status == 200)
    }

    /// A shareable configuration opens a tenant of the farm's server, whose names carry the tenant's tag; the same
    /// configuration opened for a scenario that must not share starts a server of its own, which leaves names as they
    /// are.
    @Test func ownUseStartsAServerOfItsOwnWhereTheTenantUseSharesTheFarms() async throws {
        // Arrange
        let configuration = ServerConfiguration.standard

        // Act
        let shared = try await ScenarioServer.open(configuration)
        let own = try await ScenarioServer.open(configuration, use: .own(reason: "the self-test of the own use"))
        let sharedName = shared.name("lobby")
        let ownName = own.name("lobby")
        await own.close(retaining: .discard)
        await shared.close(retaining: .discard)

        // Assert
        guard case .tenant(let tenant) = shared, case .exclusive = own else {
            Issue.record("the uses opened \(shared) and \(own)")
            return
        }
        #expect(sharedName == "lobby-\(tenant.naming.tag)")
        #expect(ownName == "lobby")
    }

    /// `apply` returns only once the follow loop applied the observation: the loop's work for each observation
    /// includes a hop to another actor, and every observation sent before `apply` returned is already recorded then.
    @Test func applyReturnsOnceTheFollowLoopAppliedTheObservation() async {
        // Arrange
        let feed = NetworkFeed()
        let applied = AppliedObservations()
        let loop = Task {
            for await observation in feed.observations {
                await applied.record(observation)
            }
        }

        // Act
        await feed.apply(.wake)
        let afterWake = await applied.recorded
        await feed.apply(.pathUnsatisfied)
        let afterPath = await applied.recorded
        feed.finish()
        await loop.value

        // Assert
        #expect(afterWake == [.wake])
        #expect(afterPath == [.wake, .pathUnsatisfied])
    }
}

/// The observations a test's follow loop applied, behind an actor hop.
private actor AppliedObservations {
    /// What was applied, in order.
    private(set) var recorded: [NetworkObservation] = []

    /// Records `observation`.
    func record(_ observation: NetworkObservation) {
        recorded.append(observation)
    }
}
