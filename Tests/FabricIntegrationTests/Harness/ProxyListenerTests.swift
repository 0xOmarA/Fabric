import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation
import Testing

/// Each listener sees only its tenant's traffic. The HTTP origin is the same disposable
/// homeserver used by the product scenarios.
func withTenantProxy(_ body: (TestTenant, FaultProxy) async throws -> Void) async throws {
    let tenant = try await ServerFarm.shared.tenant()
    let proxy = try await tenant.proxy(clock: .virtual)
    do {
        try await body(tenant, proxy)
    } catch {
        await proxy.stop()
        throw error
    }
    await proxy.stop()
}

struct ProxyListenerTests {
    /// Two tenants of one farm server each open their listener before registering a user: each registration is
    /// claimed for its tenant, so the first tenant's listener refuses the second tenant's user and forwards its own.
    @Test func tenantListenerRefusesTheUserAnotherTenantRegisteredAfterItOpened() async throws {
        let mine = try await ServerFarm.shared.tenant()
        let theirs = try await ServerFarm.shared.tenant()
        let proxy = try await mine.proxy(clock: .virtual)
        let theirProxy = try await theirs.proxy(clock: .virtual)
        let alice = try await mine.registerUser(prefix: "alice")
        let bob = try await theirs.registerUser(prefix: "bob")
        let whoami = RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami")
        let client = HarnessHTTP(baseURL: proxy.url)

        let foreign = try await client.send(whoami, bearer: bob.accessToken)
        let own = try await client.send(whoami, bearer: alice.accessToken)
        let counters = try await proxy.counters()
        await proxy.stop()
        await theirProxy.stop()

        #expect(foreign.status == 500)
        #expect(own.status == 200)
        #expect(counters.foreignToken == 1)
        #expect(counters.requests == ["GET /_matrix/client/v3/account/whoami": 2])
    }

    /// Login issues a new token that the harness has never explicitly claimed.
    @Test func loginCredentialsStayWithTheIssuingTenant() async throws {
        try await withTenantProxy { tenant, proxy in
            let user = try await tenant.registerUser(prefix: "session")
            let login = RawAdminRequest(method: .post, path: "/_matrix/client/v3/login", body: [
                "type": "m.login.password", "password": .string(user.password),
                "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)],
            ])
            let client = HarnessHTTP(baseURL: proxy.url)
            let token = try await client.send(login).document().root.decode(String.self, at: "access_token")
            let request = RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami")
            let own = try await client.send(request, bearer: token)
            #expect(own.status == 200)
            try await withTenantProxy { _, other in
                let refused = try await HarnessHTTP(baseURL: other.url).send(request, bearer: token)
                #expect(refused.status == 500)
                let counters = try await other.counters()
                #expect(counters.foreignToken == 1)
            }
        }
    }

    /// Neither an unrelated Host nor a local browser probe belongs in a scenario's recorded traffic.
    @Test func strayRequestsAreRejectedAndAccountedSeparately() async throws {
        try await withTenantProxy { _, proxy in
            let port = try #require(proxy.url.port)
            let named = await StrayRequest.send(path: "/named", authority: "localhost:\(port)", to: proxy.url)
            let fetch = await StrayRequest.send(path: "/probe", authority: "127.0.0.1:\(port)", headers: StrayRequest.nodeFetch, to: proxy.url)
            try await proxy.resetCounters()
            let strays = try await proxy.strays()
            let entries = try await proxy.log()
            #expect(named == .answered(status: 421) && fetch == .answered(status: 421))
            #expect(strays["GET /named"] == 1 && strays["GET /probe"] == 1)
            #expect(entries.isEmpty)
        }
    }

    @Test func aHeldRequestEndsWhenTheListenerCloses() async throws {
        try await withTenantProxy { _, proxy in
            try await proxy.addRule(.any, .blackHole)
            let versions = RawAdminRequest(method: .get, path: "/_matrix/client/versions")
            async let pending = HarnessHTTP(baseURL: proxy.url).send(versions)
            let held = try await proxy.awaitPending(.blackHoles, .exactly(1))
            let cancelled = try await proxy.close()
            let answer = try? await pending
            #expect(held.parked == 1)
            #expect(cancelled == 1 && answer == nil)
        }
    }
}
