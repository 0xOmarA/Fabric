internal import FabricJSON
package import Foundation

/// What the UI must collect next for a challenge. The pure output of `UIAPlanner.next`.
package enum UIANextStep: Sendable, Hashable {
    /// Ask for the account password (the identifier is the session's user).
    case collectPassword(UserIdentifier)
    /// Show policies and require explicit acceptance.
    case acceptTerms([TermsPolicy])
    /// Ask for a registration token.
    case collectRegistrationToken
    /// Ask for the email address to validate, then request a token for it.
    case collectEmailAddress
    /// Complete in the system browser, then resubmit with the session only.
    case completeInBrowser(URL, BrowserStage)
    /// An email validation is pending; poll by resubmitting after the user confirms.
    case awaitEmailValidation(ThreePidValidation)
    /// Submit `m.login.dummy` without asking.
    case submitDummy
    /// No offered flow can be completed by Fabric; the operation parks with this reason visible.
    case unsupported([UIAFlow])
}

/// Why a browser stage opens: the `m.oauth` URL from params, or the spec fallback page
/// `/_matrix/client/v3/auth/{type}/fallback/web?session=` for `sso`, `recaptcha` and unknown stages.
package enum BrowserStage: Sendable, Hashable {
    /// `m.oauth` account-management page.
    case accountManagement
    /// A fallback page for this stage type.
    case fallback(AuthStageType)
}

/// A third-party validation the executor already started: the session whose link the user must follow, or whose
/// texted or mailed code the user must type for Fabric to submit.
package struct ThreePidValidation: Sendable, Hashable {
    /// The session ID the identity server (or homeserver) returned for the token request.
    package let sid: String
    /// The client secret sent with the token request.
    package let clientSecret: String
    /// Where the code must be submitted (`submit_url` of `request_token_response.yaml`); absent when the server
    /// validates without the client (the user follows a link), so a code is never sent anywhere then.
    package let submitURL: EndpointURL?

    /// A pending validation; `submitURL` is the answer's `submit_url`, when it named one.
    package init(sid: String, clientSecret: String, submitURL: EndpointURL?) {
        self.sid = sid
        self.clientSecret = clientSecret
        self.submitURL = submitURL
    }

    /// The validation a `requestToken` `answer` opened for `clientSecret`. A `submit_url` that is not an absolute
    /// `http` or `https` URL is a protocol violation: the spec says the code must go there, so dropping it would
    /// leave the user waiting for a link that never comes.
    package init(clientSecret: String, answer: RequestTokenResponse) throws(NetworkFailure) {
        let submitURL: EndpointURL?
        switch answer.submitUrl {
        case .none:
            submitURL = nil
        case .some(let text):
            do throws(EndpointURLError) {
                submitURL = try EndpointURL(text)
            } catch {
                throw .protocolViolation(
                    .malformed(
                        JSONDecodingError(
                            path: [.key("submit_url")], failure: .constraint(JSONConstraintViolation(rule: "submitUrl.\(error)")))))
            }
        }
        self.init(sid: answer.sid, clientSecret: clientSecret, submitURL: submitURL)
    }
}

/// What the planner needs to know besides the challenge.
package struct UIAContext: Sendable, Hashable {
    /// The homeserver the fallback pages belong to.
    package let homeserver: HomeserverURL
    /// Who the user is, pre-filling the password stage.
    package let user: UserIdentifier
    /// A pending email validation, if the executor started one.
    package let pendingEmail: ThreePidValidation?

    /// A context.
    package init(homeserver: HomeserverURL, user: UserIdentifier, pendingEmail: ThreePidValidation? = nil) {
        self.homeserver = homeserver
        self.user = user
        self.pendingEmail = pendingEmail
    }
}

/// How stage types the specification does not name are treated.
package enum UnknownStagePolicy: Sendable, Hashable {
    /// Complete the stage in the spec fallback page, which works for any type.
    case fallbackPage
    /// Treat the stage as impossible, so a flow containing it is skipped.
    case unsupported
}

/// The stage types Fabric can complete itself or through a browser page.
package struct SupportedAuthStages: Sendable, Hashable {
    /// The supported stage types with a dedicated implementation or a known fallback page.
    package let types: Set<AuthStageType>
    /// What to do with a stage type outside the specification.
    package let unknownStages: UnknownStagePolicy

    /// A set of supported stages.
    package init(types: Set<AuthStageType>, unknownStages: UnknownStagePolicy) {
        self.types = types
        self.unknownStages = unknownStages
    }

    /// What the UIA engine implements: password, terms, registration token, dummy, `m.oauth`, `m.login.sso`,
    /// reCAPTCHA and email identity, plus the fallback page for unknown types. MSISDN is not among them: the one
    /// flow that answers it, the signed-out password reset (FabricAccount's `PasswordReset`), chooses its flow with
    /// a stage set of its own that holds the email or MSISDN stage alone.
    package static let fabric = SupportedAuthStages(
        types: [.password, .terms, .registrationToken, .dummy, .oauth, .sso, .recaptcha, .emailIdentity],
        unknownStages: .fallbackPage)

    /// Whether `stage` can be completed.
    package func supports(_ stage: AuthStageType) -> Bool {
        switch stage {
        case .unknown:
            switch unknownStages {
            case .fallbackPage: true
            case .unsupported: false
            }
        case .password, .recaptcha, .sso, .emailIdentity, .msisdn, .dummy, .registrationToken, .terms, .oauth:
            types.contains(stage)
        }
    }
}

/// Chooses what to do with a UIA challenge. Pure: the same challenge and context always give the same step.
///
/// The planner picks the first flow (server order) all of whose remaining stages Fabric supports,
/// preferring a flow that extends the stages already completed, and answers with the first remaining stage
/// of that flow. Browser stages cannot signal completion to a native app (the fallback page posts a message
/// to a web opener), so after the browser sheet closes Fabric resubmits with `auth: {session}`; the
/// server's answer is the only completion signal.
package enum UIAPlanner {
    /// The next step for `challenge`.
    package static func next(
        for challenge: UIAChallenge, supported: SupportedAuthStages, context: UIAContext
    ) -> UIANextStep {
        guard let flow = chosenFlow(of: challenge, supported: supported),
            let stage = flow.stages.first(where: { !challenge.completed.contains($0) })
        else {
            return .unsupported(challenge.flows)
        }
        return step(for: stage, challenge: challenge, context: context) ?? .unsupported(challenge.flows)
    }

    /// The flow the planner works on, or `nil` when none can be completed.
    package static func chosenFlow(of challenge: UIAChallenge, supported: SupportedAuthStages) -> UIAFlow? {
        let completable = challenge.flows.filter { flow in
            flow.stages.filter { !challenge.completed.contains($0) }.allSatisfy(supported.supports)
        }
        let extending = completable.first { flow in challenge.completed.allSatisfy(flow.stages.contains) }
        return extending ?? completable.first
    }

    /// The step that answers `stage`, or `nil` when the stage cannot be answered with what the challenge and
    /// context hold (a browser stage without a session, `m.oauth` without a URL).
    private static func step(for stage: AuthStageType, challenge: UIAChallenge, context: UIAContext) -> UIANextStep? {
        switch stage {
        case .password:
            return .collectPassword(context.user)
        case .terms:
            return .acceptTerms(challenge.params.termsPolicies)
        case .registrationToken:
            return .collectRegistrationToken
        case .dummy:
            return .submitDummy
        case .emailIdentity:
            return context.pendingEmail.map(UIANextStep.awaitEmailValidation) ?? .collectEmailAddress
        case .oauth:
            guard let text = challenge.params.accountManagementURL, let url = URL(string: text) else {
                return nil
            }
            return .completeInBrowser(url, .accountManagement)
        case .sso, .recaptcha, .unknown:
            guard let session = challenge.session,
                let url = FallbackPage.url(for: stage, session: session, homeserver: context.homeserver)
            else {
                return nil
            }
            return .completeInBrowser(url, .fallback(stage))
        case .msisdn:
            return nil
        }
    }
}

/// The spec's fallback pages: `GET /_matrix/client/v3/auth/{type}/fallback/web?session=`.
package enum FallbackPage {
    /// The URL of the page for `stage` in `session`, with both percent-encoded.
    package static func url(for stage: AuthStageType, session: UIASessionID, homeserver: HomeserverURL) -> URL? {
        let path = EndpointPath(
            base: .clientV3, segments: [.literal("auth"), .parameter(stage.wireValue), .literal("fallback"), .literal("web")])
        let query = QueryItem(name: "session", value: session.rawValue)
        return URL(string: homeserver.baseText + path.encoded + "?" + query.encoded)
    }
}
