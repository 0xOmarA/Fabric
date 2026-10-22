import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import Testing

/// "Sign in another device" against tuwunel (`login_token.yaml`, `capabilities.yaml` `m.get_login_token`, `login.yaml`
/// `get_login_token`): the production `ProcessRuntime` owns the account and records the server facts, the production
/// `AccountLoginTokens` gates on them and requests the token through `SignInFlows`, and a second device's production
/// `SignInModel` signs in with it. The proxy rewrites `/capabilities` and `/login`, so each side of the gate is
/// checked whatever tuwunel's defaults are.
@Suite(.serialized, .scratchDirectory)
struct SignInCodeIntegrationTests {
    /// `m.get_login_token` absent and `enabled: false` leave the action unavailable and send no `POST /login/get_token`
    /// even when asked; `enabled: true` makes it available, the password stage is answered and the token issued. A
    /// second device whose `/login` lists `m.login.token` with `get_login_token: true` signs in with it as the same
    /// user on a new device; the same token a second time is refused with the sign-in code's notice.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)))
    func signInAnotherDeviceTokenFollowsTheCapabilityAndSignsInOnce() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("codes")
            let flows = SignInFlows(
                sender: scenario.coordinator, authenticator: UnavailableBrowser(), channel: .release, estimate: ServerClockEstimate(time: .system),
                time: .system)
            let variants: [JSONValue?] = [nil, ["enabled": false], ["enabled": true]]
            var gates: [LoginTokenAvailability] = []
            var issues: [LoginTokenIssue] = []
            var asked: [[UIAStageRequest]] = []
            var requestsAfterEach: [Int] = []
            for variant in variants {
                let rule = try await scenario.proxy.addRule(
                    .exactPath("/_matrix/client/v3/capabilities", method: .get), .rewrite([.set(path: "capabilities", value: Self.capabilities(variant))]))
                let runtime = try scenario.processRuntime()
                let running = Task { await runtime.run() }
                let owner = try await scenario.owner(of: device, in: runtime)
                let expected: Bool?? = .some(variant.map { $0 == ["enabled": true] })
                try await eventually("the owner recorded the capability", timeout: .seconds(60)) {
                    try await Self.recordedLoginTokenCapability(in: owner.readers) == expected
                }
                let tokens = AccountLoginTokens(
                    account: device.account.key, homeserver: scenario.homeserver, user: device.user.userID, readers: owner.readers,
                    feed: owner.feed, flows: flows)
                let responder = ScriptedUIAResponder(answers: [.password(Passphrase(device.user.password))])
                gates.append(await tokens.availability())
                issues.append(await tokens.issue(responder: responder))
                asked.append(responder.asked)
                requestsAfterEach.append(try await Self.tokenRequests(at: scenario.proxy))
                await runtime.quit(.terminating)
                await running.value
                try await scenario.proxy.removeRule(rule)
            }
            guard case .issued(let token, let lifetime) = issues.last else {
                Issue.record("no token was issued: \(issues)")
                return
            }
            _ = try await scenario.proxy.addRule(
                .exactPath("/_matrix/client/v3/login", method: .get),
                .rewrite([.set(path: "flows", value: [["type": "m.login.password"], ["type": "m.login.token", "get_login_token": true]])]))
            let completion = SignInCodeCompletion()
            let first = await Self.signInPage(flows: flows, completion: completion, server: scenario.proxy.url)
            let second = await Self.signInPage(flows: flows, completion: completion, server: scenario.proxy.url)

            // Act
            await first.signIn(code: " \(token.revealForDisplay())\n")
            let signedIn = try await Self.settled(first) { if case .signedIn = $0 { true } else { false } }
            await second.signIn(code: token.revealForDisplay())
            let replayed = try await Self.settled(second) { if case .choosing(_, .some) = $0 { true } else { false } }
            let sessions = completion.sessions
            var owners: [DeviceOwner] = []
            for session in sessions {
                owners.append(try await Self.whoami(session.tokens.access, at: scenario))
            }

            // Assert
            #expect(gates == [.unavailable(.notAdvertised), .unavailable(.disabled), .available])
            #expect(issues.dropLast() == [.unavailable(.notAdvertised), .unavailable(.disabled)])
            #expect(requestsAfterEach == [0, 0, 2])
            #expect(asked.map { $0.map(\.step) } == [[], [], [.collectPassword(.user(device.user.userID.rawValue))]])
            #expect(lifetime > .zero && lifetime <= .seconds(120))
            #expect(signedIn == .signedIn(SignInCodeCompletion.account))
            #expect(sessions.map(\.userId) == [device.user.userID])
            #expect(sessions.first?.deviceId != device.user.deviceID)
            #expect(owners == sessions.map { DeviceOwner(user: $0.userId.rawValue, device: $0.deviceId.rawValue) })
            guard case .choosing(let options, let notice) = replayed else {
                Issue.record("the replayed code ended in \(replayed)")
                return
            }
            #expect(options.acceptsSignInCode)
            #expect(notice == .signInCodeRejected)
        }
    }

    /// The `capabilities` object the proxy serves: the default room version and, when given, `m.get_login_token`.
    static func capabilities(_ getLoginToken: JSONValue?) -> JSONValue {
        let versions: JSONValue = ["default": "11", "available": ["11": "stable"]]
        guard let getLoginToken else {
            return ["m.room_versions": versions]
        }
        return ["m.room_versions": versions, "m.get_login_token": getLoginToken]
    }

    /// The `enabled` flag of `m.get_login_token` in the stored facts, absent when the capability is not listed, and a
    /// marker that never matches while the capabilities are not known yet.
    static func recordedLoginTokenCapability(in readers: ReaderPool) async throws -> Bool?? {
        let stored = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
        guard case .known(let capabilities) = stored.values.capabilities else {
            return .none
        }
        return .some(capabilities.getLoginToken?.enabled)
    }

    /// The number of `POST /login/get_token` requests the proxy forwarded so far.
    static func tokenRequests(at proxy: FaultProxy) async throws -> Int {
        try await proxy.log().filter { $0.path == "/_matrix/client/v1/login/get_token" }.count
    }

    /// A sign-in page of a second device that looked `server` up and shows its methods.
    @MainActor
    static func signInPage(flows: SignInFlows, completion: SignInCodeCompletion, server: URL) async -> SignInModel {
        let model = SignInModel(backend: flows, accounts: completion, deviceName: "Second Mac")
        model.submitServer(server.absoluteString)
        _ = try? await settled(model) { if case .choosing = $0 { true } else { false } }
        return model
    }

    /// The model's state once `done` holds for it.
    @MainActor
    static func settled(_ model: SignInModel, until done: @escaping (SignInState) -> Bool) async throws -> SignInState {
        try await eventuallyFinds("the sign-in page settled", timeout: .seconds(60)) { @MainActor () -> SignInState? in
            done(model.state) ? model.state : nil
        }
    }

    /// Who `token` belongs to, asked of the server directly.
    static func whoami(_ token: AccessToken, at scenario: RuntimeScenario) async throws -> DeviceOwner {
        let response = try await HarnessHTTP(baseURL: scenario.instance.baseURL).send(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), bearer: token.revealForAuthorizationHeader()
        ).requiring(status: 200..<300, path: "whoami")
        let root = try response.document().root
        return DeviceOwner(user: try root.decode(String.self, at: "user_id"), device: try? root.decode(String.self, at: "device_id"))
    }
}

/// Account creation on the second device, recording the sessions it was given instead of creating stores: the oracle
/// is the server's `whoami` of each session, which the test asks itself.
final class SignInCodeCompletion: AccountCompleting, Sendable {
    /// The account every completion answers.
    static let account = try! AccountKey("c0dec0dec0dec0dec0dec0dec0dec0de")
    /// The sessions so far.
    private let completed = Mutex<[SignedInSession]>([])

    /// The sessions completed so far.
    var sessions: [SignedInSession] {
        completed.withLock { $0 }
    }

    /// Records the session and answers the account.
    func complete(_ session: SignedInSession) async throws(AccountCreationFailure) -> AccountKey {
        completed.withLock { $0.append(session) }
        return Self.account
    }
}

/// A browser that cannot be shown: no step of this suite opens one.
struct UnavailableBrowser: WebAuthenticator {
    /// Refuses at once.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}
