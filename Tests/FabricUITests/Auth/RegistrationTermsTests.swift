import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestTime
import Foundation
import Synchronization
import Testing

@testable import FabricUI

/// Registration's `m.login.terms` stage over the parts `SignInSurface` composes: the registration form over the real
/// `SignInFlows` executor, the production browser sheet and the shared stage sheet, with only the request sender
/// recorded. The spec asks for a checkbox per policy and an answer only once each is accepted, and for registration to
/// stop with an error on invalid parameters (`m.login.terms`). The capability tests through the app's composition root
/// are `SignInCompositionTests`'s terms scenarios.
@MainActor
struct RegistrationTermsTests {
    /// The account the registration creates.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// The form and its sheet over `server`, composed the way `SignInSurface` composes them.
    private static func composed(_ server: RecordingRegistrationServer) -> ComposedRegistration {
        let time = ManualTimeSource()
        let flows = SignInFlows(
            sender: server, authenticator: SystemWebAuthenticator(starter: ScriptedSessionStarter()), channel: .release,
            estimate: ServerClockEstimate(time: time.timeSource), time: time.timeSource)
        let stages = UIAStageModel()
        let model = RegistrationModel(
            backend: flows, accounts: ScriptedAccountCompletion(.success(account)), homeserver: AuthFixtures.homeserver, stages: stages,
            deviceName: "Fabric on Mac")
        return ComposedRegistration(model: model, stages: stages)
    }

    /// Two policies: accepting with one ticked sends nothing; once both are ticked the next `/register` carries an
    /// `auth` of exactly the stage type and the session, and the account is created.
    @Test func termsAreSubmittedOnlyOnceEveryPolicyIsTicked() async throws {
        // Arrange
        let server = RecordingRegistrationServer(
            termsParams:
                """
                {"policies":{"privacy_policy":{"version":"1.2","en":{"name":"Privacy Policy","url":"https://example.org/privacy-en"}},"terms_of_service":{"version":"2.0","en":{"name":"Terms of Service","url":"https://example.org/tos-en"}}}}
                """)
        let composed = Self.composed(server)
        let model = composed.model
        let stages = composed.stages
        model.register(username: "ada", password: "pw", confirmation: "pw")
        await awaitCondition { Self.isAcceptingTerms(stages.state) || Self.hasFailed(model.state) }

        // Act
        stages.setAccepted("privacy_policy", true)
        stages.acceptTerms()
        let early = (state: stages.state, requests: server.registerBodies.count)
        stages.setAccepted("terms_of_service", true)
        stages.acceptTerms()
        await awaitCondition { Self.hasEnded(model.state) || stages.state != .idle }
        let end = model.state

        // Assert
        guard case .acceptingTerms = early.state else {
            Issue.record("the terms were answered with one policy ticked: \(early.state)")
            return
        }
        #expect(early.requests == 1)
        let bodies = server.registerBodies
        #expect(bodies.count == 2)
        #expect(bodies.first.map { $0["auth"] == nil } == true)
        guard case .object(let auth)? = bodies.last?["auth"] else {
            Issue.record("the second /register carried no auth object")
            return
        }
        #expect(Set(auth.members.map(\.key)) == ["type", "session"])
        #expect(auth["type"] == "m.login.terms")
        #expect(auth["session"] == "terms-session")
        #expect(end == .completed(Self.account))
    }

    /// Terms whose policy has no version end the registration with the terms notice: the sheet never shows the
    /// stage and no `/register` goes out after the challenge.
    @Test func invalidTermsEndTheRegistrationWithTheTermsNotice() async throws {
        // Arrange
        let server = RecordingRegistrationServer(
            termsParams: "{\"policies\":{\"tos\":{\"en\":{\"name\":\"Terms\",\"url\":\"https://example.org/tos\"}}}}")
        let composed = Self.composed(server)
        let model = composed.model
        let stages = composed.stages

        // Act
        model.register(username: "ada", password: "pw", confirmation: "pw")
        await awaitCondition { Self.hasFailed(model.state) || stages.state != .idle }
        let end = model.state
        let sheet = stages.state

        // Assert
        let notice = SignInNotice.registrationAbandoned(.invalidParameters(.terms(.policy(id: "tos", .versionMissing))))
        #expect(sheet == .idle, "the sheet showed invalid terms: \(sheet)")
        #expect(end == .filling(.failed(notice)))
        #expect(AuthCopy.registrationProblem(.failed(notice)) == AuthCopy.termsUnusable)
        #expect(server.registerBodies.count == 1)
    }

    /// Whether the sheet shows the terms stage.
    private static func isAcceptingTerms(_ state: UIAStageState) -> Bool {
        if case .acceptingTerms = state {
            return true
        }
        return false
    }

    /// Whether the form shows a failure.
    private static func hasFailed(_ state: RegistrationFormState) -> Bool {
        if case .filling(.some) = state {
            return true
        }
        return false
    }

    /// Whether the registration ended, created or failed.
    private static func hasEnded(_ state: RegistrationFormState) -> Bool {
        if case .completed = state {
            return true
        }
        return hasFailed(state)
    }
}

/// The registration form and the stage sheet it routes stages to.
@MainActor
struct ComposedRegistration {
    /// The form.
    let model: RegistrationModel
    /// The sheet.
    let stages: UIAStageModel
}

/// A transport answering a registration whose only flow is `m.login.terms`: every name is free, a `/register`
/// without an `m.login.terms` answer gets the 401 challenge with the given terms parameters, and one with it
/// registers `@ada:example.org`. It records each `/register` body.
final class RecordingRegistrationServer: RequestSender {
    /// The `m.login.terms` parameters of the challenge, as JSON text.
    private let termsParams: String
    /// The `/register` bodies so far.
    private let bodies = Mutex<[JSONObject]>([])

    /// A server whose challenge carries `termsParams`.
    init(termsParams: String) {
        self.termsParams = termsParams
    }

    /// The `/register` bodies so far, in order.
    var registerBodies: [JSONObject] {
        bodies.withLock { $0 }
    }

    /// Records a `/register` and answers it, and answers the availability check.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        switch E.operation {
        case .checkUsernameAvailability:
            return try Self.received(CheckUsernameAvailabilityResponse(available: true), as: E.Response.self, options: options)
        case .register:
            let body = try Self.object(of: endpoint.body)
            bodies.withLock { $0.append(body) }
            guard case .object(let auth)? = body["auth"], auth["type"] == "m.login.terms" else {
                throw .interactiveAuthRequired(try challenge())
            }
            let response = RegisterResponse(
                userId: try Self.userId(), accessToken: AccessToken("access-ada"), deviceId: try Self.deviceId())
            return try Self.received(response, as: E.Response.self, options: options)
        default:
            throw .localFault(.unclassifiedTransportOutcome)
        }
    }

    /// The same as `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }

    /// The 401 challenge: flow `[m.login.terms]` in session `terms-session` with the terms parameters.
    private func challenge() throws(NetworkFailure) -> UIAChallenge {
        let text = "{\"session\":\"terms-session\",\"flows\":[{\"stages\":[\"m.login.terms\"]}],\"params\":{\"m.login.terms\":\(termsParams)}}"
        do {
            return try UIAChallenge(json: try JSONDocument.parse(Array(text.utf8)).root)
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
    }

    /// `value` as the endpoint's response.
    private static func received<Value, Response: Sendable>(_ value: Value, as type: Response.Type, options: SendOptions) throws(NetworkFailure)
        -> Received<Response>
    {
        guard let typed = value as? Response else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        return Received(value: typed, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
    }

    /// The JSON object of a request body.
    private static func object(of body: RequestBody) throws(NetworkFailure) -> JSONObject {
        guard case .json(let json) = body, case .object(let object)? = try? JSONDocument.parse(json.bytes).root.value() else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        return object
    }

    /// The registered user.
    private static func userId() throws(NetworkFailure) -> UserId {
        do {
            return try UserId("@ada:example.org")
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
    }

    /// The registered device.
    private static func deviceId() throws(NetworkFailure) -> DeviceId {
        do {
            return try DeviceId("ADADEVICE")
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
    }
}
