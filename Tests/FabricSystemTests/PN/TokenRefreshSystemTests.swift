import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The proactive refresh across owners (EI 1.10, PN 1.3.5; C57, R2-PERFORMANCE-06): the schedule a first owner commits
/// is honoured by the next one, on a server with short-lived access tokens.
@Suite(.serialized, .scratchDirectory)
struct TokenRefreshSystemTests {
    /// C57: tuwunel issues 60 s access tokens with refresh tokens; the user signs in with a refresh token through an app
    /// host (the host's `provision` line with `refreshToken`, `expiresInMilliseconds` and the login answer's `Date` as
    /// `issuedAt`); the app quits before the half-life and the agent owns: at about the half-life the agent refreshes
    /// (one `/refresh` from it), and no request was answered 401 before that refresh.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func proactiveRefreshFiresInAgentAfterHandoverAtHalfLife() async throws {
        try await TokenScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let app = try await scenario.launch(.app)
            let login = try await scenario.loginWithRefresh()
            let account = try await scenario.provision(login, through: app)
            try await app.waitForOwning(account)
            try await app.quit()
            try await agent.waitForOwning(account)
            let mark = try await scenario.proxy.log().count

            // Act
            try await eventually("the agent refreshes", timeout: .seconds(90), interval: .milliseconds(500)) {
                try await scenario.proxy.log(since: mark).contains { $0.path == "/_matrix/client/v3/refresh" && $0.status == 200 }
            }
            let entries = try await scenario.proxy.log(since: mark)
            let refreshIndex = entries.firstIndex { $0.path == "/_matrix/client/v3/refresh" } ?? entries.endIndex
            let unauthorized = entries[..<refreshIndex].filter { $0.status == 401 }.map(\.path)

            // Assert
            #expect(unauthorized.isEmpty, "answered 401 before the refresh: \(unauthorized)")
            #expect(entries.filter { $0.path == "/_matrix/client/v3/refresh" }.count == 1)
        }
    }
}

/// A test root over a tuwunel with short-lived access tokens and refresh tokens, behind the fault proxy: the parts of
/// `SystemScenario` this test needs, with the server variant `SystemScenario` does not offer.
final class TokenScenario: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// The proxy every host request goes through.
    let proxy: FaultProxy
    /// The data root.
    let root: URL
    /// Where host logs go.
    let folder: URL
    /// The hosts started.
    private let hosts = HostList()

    /// Runs `body` against a fresh server with 60 s access tokens, and tears everything down.
    static func with<Result: Sendable>(_ body: @Sendable (TokenScenario) async throws -> Result) async throws -> Result {
        let variant = InstanceVariant(suite: "system", tokens: .shortLived(access: .seconds(60), refresh: .seconds(600), grace: .zero, expiredRefresh: .softLogout))
        let instance = try await TuwunelInstance.start(variant)
        let proxy: FaultProxy
        do {
            proxy = try await FaultProxy.start(upstream: instance.baseURL)
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let outcome: Swift.Result<Result, any Error>
        do {
            let scenario = TokenScenario(
                instance: instance, proxy: proxy, root: try TestScratch.newFolder(named: "token-root"),
                folder: try await HarnessPool.shared.allocateDirectory(suite: "fabric-host"))
            do {
                outcome = .success(try await body(scenario))
            } catch {
                outcome = .failure(error)
            }
            await scenario.hosts.stopAll()
        } catch {
            outcome = .failure(error)
        }
        await proxy.stop()
        switch outcome {
        case .success: await instance.stop()
        case .failure: await instance.stop(retaining: .keep)
        }
        return try outcome.get()
    }

    /// A scenario over started parts.
    private init(instance: TuwunelInstance, proxy: FaultProxy, root: URL, folder: URL) {
        self.instance = instance
        self.proxy = proxy
        self.root = root
        self.folder = folder
    }

    /// Starts a host of `role` on the root.
    func launch(_ role: HostRoleArgument) async throws -> SystemHost {
        let host = try await SystemHost.launch(
            role: role, root: root, center: root.appending(path: "notification-center.jsonl", directoryHint: .notDirectory), folder: folder,
            name: "token-host-\(await hosts.count)-\(role.rawValue)", crashPoints: [], arguments: [])
        await hosts.append(host)
        return host
    }

    /// Registers a user and logs a device in with `refresh_token: true`.
    func loginWithRefresh() async throws -> RefreshLogin {
        let user = try await instance.registerUser(prefix: "refresh")
        let response = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)], "password": .string(user.password),
                    "refresh_token": true,
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        guard let date = response.headers["date"] else {
            throw HarnessFailure.malformed(what: "login answer", reason: "no Date header")
        }
        return RefreshLogin(
            user: user.userID, device: try root.decode(DeviceId.self, at: "device_id"), accessToken: try root.decode(String.self, at: "access_token"),
            refreshToken: try root.decode(String.self, at: "refresh_token"), expiresIn: try root.decode(Int64.self, at: "expires_in_ms"), issuedAt: date)
    }

    /// Signs `login` in through `host` with the proxy as homeserver; returns the account key.
    func provision(_ login: RefreshLogin, through host: SystemHost) async throws -> AccountKey {
        let result = try await host.command(
            "provision",
            [
                "user": .string(login.user.rawValue), "device": .string(login.device.rawValue), "accessToken": .string(login.accessToken),
                "refreshToken": .string(login.refreshToken), "expiresInMilliseconds": .number(JSONNumber(login.expiresIn)), "issuedAt": .string(login.issuedAt),
                "homeserver": .string(proxy.url.absoluteString),
            ])
        return try result.decode(AccountKey.self, at: "account")
    }
}

/// A login with a refresh token.
struct RefreshLogin: Sendable {
    /// The user.
    let user: UserId
    /// The device.
    let device: DeviceId
    /// The access token.
    let accessToken: String
    /// The refresh token.
    let refreshToken: String
    /// The access token's lifetime in milliseconds.
    let expiresIn: Int64
    /// The login answer's `Date` header: when the server issued the tokens, on its clock.
    let issuedAt: String
}

/// The hosts a `TokenScenario` started, stopped at teardown.
actor HostList {
    /// The hosts.
    private var hosts: [SystemHost] = []

    /// How many were started.
    var count: Int {
        hosts.count
    }

    /// Records a host.
    func append(_ host: SystemHost) {
        hosts.append(host)
    }

    /// Stops every host.
    func stopAll() async {
        for host in hosts {
            await host.stop()
        }
    }
}
