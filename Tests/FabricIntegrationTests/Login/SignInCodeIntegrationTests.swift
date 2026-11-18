import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Synchronization
import Testing

/// "Sign in another device" against tuwunel (`login_token.yaml`, `capabilities.yaml` `m.get_login_token`, `login.yaml`
/// `get_login_token`): an account signed in through the production sign-in sheet and owned by the production
/// `ProcessRuntime`, whose `ServerFactsLoop` records the capability the proxy rewrote `/capabilities` to list, the
/// production `AccountLoginTokens` gating on those stored facts and requesting the token through `SignInFlows`, and a
/// second device's production `SignInModel` signing in with it. The capability's absent and `false` forms are checked
/// through the app composition (`LoginTokenCompositionTests`) and the gate itself (`LoginTokenModelTests`); here the
/// server's side is the subject: tuwunel's UIA for the request, its token's single use, and its `whoami` of the session.
///
/// Every wait is on an event that is sure to come (docs/TESTING.md 2, "Waiting"): the sheets' own state changes, the
/// coordinator's ownership changes and the commits of the account's store. The token's sign-in flows and the second
/// device's registration probe (its 5 s) run on a manual clock that never moves, so no step depends on how fast tuwunel answers;
/// the runner's watchdog is the only hang guard.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignInCodeIntegrationTests {
    /// With `m.get_login_token` enabled in the account's recorded facts the action is available: the password stage is
    /// answered and tuwunel issues a token whose lifetime is exactly the `login_token_ttl` it was configured with (the
    /// harness gives one year, so no step can cross a real expiry). A second device whose `/login` lists
    /// `m.login.token` with `get_login_token: true` signs in with the pasted token (whitespace around it trimmed) as the
    /// same user on a new device, which tuwunel's `whoami` confirms; the same token a second time is refused with the
    /// sign-in code's notice.
    @Test func signInCodeFromTheRecordedCapabilitySignsInAnotherDeviceOnce() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "signin-codes")) { @MainActor scenario in
            // Arrange
            let alice = try await scenario.instance.registerUser(prefix: "codes")
            let configuredLifetime = try Self.loginTokenLifetime(of: scenario.instance)
            _ = try await scenario.proxy.addRule(
                .exactPath("/_matrix/client/v3/capabilities", method: .get),
                .rewrite([.set(path: "capabilities", value: Self.capabilities(["enabled": true]))]))
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let account = try Self.account(of: await scenario.signInOnTheSheet(user: alice.userID.rawValue, password: alice.password))
            let owner = try await scenario.acquired(account, in: runtime)
            let recorded = try await Self.recordedCapabilities(in: owner)
            let clock = ManualTimeSource().timeSource
            let flows = SignInFlows(
                sender: scenario.coordinator, authenticator: NoBrowser(), channel: .tests, estimate: ServerClockEstimate(time: clock),
                time: clock)
            let tokens = AccountLoginTokens(
                account: account, homeserver: scenario.homeserver, user: alice.userID, readers: owner.readers, feed: owner.feed, flows: flows)
            let responder = ScriptedUIAResponder(answers: [.password(Passphrase(alice.password))])
            let gate = await tokens.availability()
            let issue = await tokens.issue(responder: responder)
            let asked = responder.asked.map(\.step)
            let tokenRequests = try await scenario.proxy.log().filter { $0.path == "/_matrix/client/v1/login/get_token" }.count
            _ = try await scenario.proxy.addRule(
                .exactPath("/_matrix/client/v3/login", method: .get),
                .rewrite([.set(path: "flows", value: [["type": "m.login.password"], ["type": "m.login.token", "get_login_token": true]])]))
            let completion = SignInCodeCompletion()
            let first = await Self.methodsPage(flows: flows, completion: completion, server: scenario.homeserver)
            let second = await Self.methodsPage(flows: flows, completion: completion, server: scenario.homeserver)
            guard case .issued(let token, let lifetime) = issue else {
                Issue.record("no token was issued: \(issue)")
                await runtime.quit(.terminating)
                await running.value
                return
            }

            // Act
            first.signIn(code: " \(token.revealForDisplay())\n")
            let signedIn = await untilState(of: first) { if case .working = $0 { false } else { true } }
            second.signIn(code: token.revealForDisplay())
            let replayed = await untilState(of: second) { if case .working = $0 { false } else { true } }
            let sessions = completion.sessions
            var owners: [DeviceOwner] = []
            for session in sessions {
                owners.append(try await Self.whoami(session.tokens.access, at: scenario))
            }
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(recorded.getLoginToken?.enabled == true)
            #expect(gate == .available)
            #expect(asked == [.collectPassword(.user(alice.userID.rawValue))])
            #expect(tokenRequests == 2)
            #expect(lifetime == configuredLifetime)
            #expect(signedIn == .signedIn(SignInCodeCompletion.account))
            #expect(sessions.map(\.userId) == [alice.userID])
            #expect(sessions.first?.deviceId != alice.deviceID)
            #expect(owners == sessions.map { DeviceOwner(user: $0.userId.rawValue, device: $0.deviceId.rawValue) })
            guard case .choosing(let options, let notice) = replayed else {
                Issue.record("the replayed code ended in \(replayed)")
                return
            }
            #expect(options.acceptsSignInCode)
            #expect(notice == .signInCodeRejected)
        }
    }

    /// The `capabilities` object the proxy serves: the default room version and `m.get_login_token` as given.
    static func capabilities(_ getLoginToken: JSONValue) -> JSONValue {
        ["m.room_versions": ["default": "11", "available": ["11": "stable"]], "m.get_login_token": getLoginToken]
    }

    /// The lifetime of the login tokens `instance` issues: the `login_token_ttl` (milliseconds) of its `tuwunel.toml`.
    static func loginTokenLifetime(of instance: TuwunelInstance) throws -> Duration {
        let configuration = try String(contentsOf: instance.directory.appending(path: "tuwunel.toml"), encoding: .utf8)
        guard let match = configuration.firstMatch(of: /login_token_ttl = ([0-9]+)/), let milliseconds = Int64(match.output.1) else {
            throw SignInCodeFailure.noLoginTokenLifetime
        }
        return .milliseconds(milliseconds)
    }

    /// The account the sheet created.
    static func account(of state: SignInState) throws -> AccountKey {
        guard case .signedIn(let created) = state else {
            throw SignInCodeFailure.notSignedIn(String(describing: state))
        }
        return created
    }

    /// The capabilities the owner's facts loop recorded in the account's store, read at every commit of its store until
    /// the facts are no longer unknown; a recorded failure to read them is thrown, so a wrong answer fails the test at
    /// once.
    static func recordedCapabilities(in owner: AccountRuntime) async throws -> ServerCapabilities {
        let readers = owner.readers
        let found = await CommitWait.until(feed: owner.feed) { () async -> Result<Knowledge<ServerCapabilities>, StoreFailure>? in
            do throws(StoreFailure) {
                let stored = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
                if case .unknown = stored.capabilities {
                    return nil
                }
                return .success(stored.capabilities)
            } catch {
                return .failure(error)
            }
        }
        guard case .known(let capabilities) = try found?.get() else {
            throw SignInCodeFailure.capabilitiesNotRecorded(String(describing: found))
        }
        return capabilities
    }

    /// A second device's sign-in page that looked `server` up, once the look-up and its registration probe have ended.
    static func methodsPage(flows: SignInFlows, completion: SignInCodeCompletion, server: HomeserverURL) async -> SignInModel {
        let model = SignInModel(backend: flows, accounts: completion, deviceName: "Second Mac", time: ManualTimeSource().timeSource)
        model.submitServer(server.baseText)
        _ = await untilState(of: model) { if case .discovering = $0 { false } else { true } }
        return model
    }

    /// Who `token` belongs to, asked of the server directly.
    static func whoami(_ token: AccessToken, at scenario: GuestScenario) async throws -> DeviceOwner {
        let response = try await HarnessHTTP(baseURL: scenario.instance.baseURL).send(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), bearer: token.revealForAuthorizationHeader()
        ).requiring(status: 200..<300, path: "whoami")
        let root = try response.document().root
        return DeviceOwner(user: try root.decode(String.self, at: "user_id"), device: try? root.decode(String.self, at: "device_id"))
    }
}

/// Why the scenario could not go on.
enum SignInCodeFailure: Error {
    /// The sheet did not end signed in.
    case notSignedIn(String)
    /// The owner's store holds no capabilities answer.
    case capabilitiesNotRecorded(String)
    /// The server's configuration names no login-token lifetime.
    case noLoginTokenLifetime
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

    /// Records a member's session and answers the account; a sign-in code never makes a guest.
    func complete(_ grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey {
        guard case .member(let session) = grant else {
            throw .identifiers
        }
        completed.withLock { $0.append(session) }
        return Self.account
    }
}
