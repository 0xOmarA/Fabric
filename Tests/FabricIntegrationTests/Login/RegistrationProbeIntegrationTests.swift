import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The registration probe of the sign-in page through the production executor (`SignInModel` over `SignInFlows`, the
/// request coordinator and the URLSession transport, tuwunel behind the fault proxy; DESIGN 3.22.5 route 3, EI S14).
/// tuwunel takes registrations with a token, so its answer to `POST /register` with `{}` is a 401 listing the token
/// stage: registration is open. The proxy plays the closed and the unavailable server.
///
/// Every wait is on the sheet's own state changes or the proxy's parked requests (docs/TESTING.md 2, "Waiting"); the
/// sheet measures the probes' 5 s on a manual clock that never moves, so the page waits for the probes' real answers
/// however slowly tuwunel gives them.
@Suite(.reservedServerSlots(1))
@MainActor
struct RegistrationProbeIntegrationTests {
    /// The path of the registration endpoint.
    private static let register = "/_matrix/client/v3/register"

    /// A sign-in sheet looking up the proxy, and the methods page it ends on.
    private static func open(_ env: LoginEnvironment) async -> SignInModel {
        let model = SignInModel(backend: env.flows, accounts: RefusingCompletion(), deviceName: nil, time: ManualTimeSource().timeSource)
        model.submitServer(env.homeserver.baseText)
        _ = await untilState(of: model) { if case .discovering = $0 { false } else { true } }
        return model
    }

    /// The methods page `model` shows.
    private static func options(of model: SignInModel) -> SignInOptions? {
        if case .choosing(let options, _) = model.state {
            return options
        }
        return nil
    }

    /// The probe goes out only once `GET /login` has answered: while the proxy holds that answer no `POST /register` is
    /// on the wire. Then it is sent anonymously with the body `{}`, tuwunel's 401 with the token flow offers Create
    /// Account… with that flow, and going back and continuing with the same server sends no second probe.
    @Test func registrationProbeFollowsTheLoginAnswerAndOffersTuwunelsTokenFlowOnce() async throws {
        try await LoginEnvironment.with(variant: InstanceVariant(suite: "n06-probe-open")) { @MainActor env in
            // Arrange
            try await env.proxy.addRule(.exactPath("/_matrix/client/v3/login", method: .get), .hold(name: "login", until: .release), times: 1)
            let mark = try await env.proxy.logMark()
            let model = SignInModel(backend: env.flows, accounts: RefusingCompletion(), deviceName: nil, time: ManualTimeSource().timeSource)

            // Act
            model.submitServer(env.homeserver.baseText)
            _ = try await env.proxy.awaitParked(.exactly(1))
            let whileHeld = try await env.proxy.log(since: mark)
            _ = try await env.proxy.release(name: "login")
            _ = await untilState(of: model) { if case .discovering = $0 { false } else { true } }
            let first = model.state
            model.chooseAnotherServer()
            model.submitServer(env.homeserver.baseText)
            _ = await untilState(of: model) { if case .discovering = $0 { false } else { true } }
            let log = try await env.proxy.finishedLog(since: mark)

            // Assert
            let probes = log.filter { $0.method == "POST" && $0.path == Self.register }
            let loginIndex = try #require(log.first { $0.method == "GET" && $0.path == "/_matrix/client/v3/login" }?.index)
            let metadataIndex = try #require(log.first { $0.path == "/_matrix/client/v1/auth_metadata" }?.index)
            let bodies = env.sent.bodies(.post, path: Self.register).map { String(decoding: $0, as: UTF8.self) }
            let page = try #require(Self.options(of: model))
            #expect(!whileHeld.contains { $0.path == Self.register })
            #expect(probes.count == 1)
            #expect(probes.allSatisfy { $0.accessToken == nil && $0.query.isEmpty && $0.status == 401 })
            #expect(probes.allSatisfy { $0.index > loginIndex && $0.index > metadataIndex })
            #expect(bodies == ["{}"])
            #expect(page.registration == .offered(RegistrationOffer(flows: [UIAFlow(stages: [.registrationToken])])))
            #expect(page.controls.contains(.legacyRegistration))
            #expect(model.state == first)
        }
    }

    /// A 403 `M_FORBIDDEN` (the server does not permit registering) removes Create Account…: no legacy control, and the
    /// form is never handed over.
    @Test func forbiddenRegistrationProbeRemovesCreateAccount() async throws {
        try await LoginEnvironment.with(variant: InstanceVariant(suite: "n06-probe-closed")) { @MainActor env in
            // Arrange
            try await env.proxy.addRule(
                .exactPath(Self.register, method: .post),
                .replace(
                    ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "Registration is disabled"])),
                    forward: .never),
                times: 1)
            let model = await Self.open(env)
            let methods = model.state

            // Act
            model.requestRegistration()

            // Assert
            let page = try #require(Self.options(of: model))
            #expect(page.registration == .notOffered)
            #expect(!page.controls.contains(.legacyRegistration))
            #expect(page.probeLines == ProbeLines(underForgotPassword: nil, underCreateAccount: nil))
            #expect(model.state == methods)
        }
    }

    /// When the server answers both probes with a 503, the page is drawn with both links waiting and one "Checking with
    /// example.org…" line under Create Account…, and the form cannot be handed over yet.
    @Test func unavailableServerShowsOneCheckingLineForBothProbes() async throws {
        try await LoginEnvironment.with(variant: InstanceVariant(suite: "n06-probe-unavailable")) { @MainActor env in
            // Arrange
            let unavailable = ReplacementResponse(status: 503, body: .json(["errcode": "M_UNKNOWN", "error": "Try later"]))
            try await env.proxy.addRule(.exactPath(Self.register, method: .post), .replace(unavailable, forward: .never))
            try await env.proxy.addRule(.exactPath("/_matrix/client/v3/account/password", method: .post), .replace(unavailable, forward: .never))
            let model = await Self.open(env)
            let methods = model.state

            // Act
            model.requestRegistration()

            // Assert
            let page = try #require(Self.options(of: model))
            let probes = try await env.proxy.finishedLog { $0.method == "POST" && $0.path == Self.register }
            #expect(page.registration == .checking)
            #expect(page.passwordReset == .checking)
            #expect(page.probeLines == ProbeLines(underForgotPassword: nil, underCreateAccount: .checking))
            #expect(page.controls.contains(.legacyRegistration))
            #expect(model.state == methods)
            #expect(probes.map(\.status) == [503])
        }
    }
}

/// An account completion the scenarios never reach: no session is issued.
private struct RefusingCompletion: AccountCompleting {
    /// Records the unexpected session and refuses it.
    func complete(_ grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey {
        Issue.record("a session was issued: \(grant)")
        throw .identifiers
    }
}
