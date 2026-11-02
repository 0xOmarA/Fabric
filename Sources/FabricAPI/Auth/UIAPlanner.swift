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
    /// Ask for the phone number (and its country) to validate, then request a token for it.
    case collectPhoneNumber
    /// A text message went to the number: take the code it carries for the session's `submit_url`
    /// (`PhoneValidation.code` is `.submitURL`) or the user's word that they followed it (`.serverValidates`), or
    /// send it again.
    case awaitPhoneValidation(PhoneValidation)
    /// Submit `m.login.dummy` without asking.
    case submitDummy
    /// Submit `m.login.terms` without asking: its `policies` object lists no policy, so there is nothing to show or
    /// accept (`m.login.terms_params.yaml` requires only the object), and the stage is answered once with no page.
    case submitTerms
    /// No offered flow can be completed by Fabric; the operation parks with this reason visible.
    case unsupported([UIAFlow])
    /// The chosen flow needs a stage whose parameters are invalid. The spec says registration stops with an error
    /// presented to the user (`m.login.terms`), so nothing is asked and nothing is submitted, and no other flow is
    /// tried.
    case invalidParameters(UIAParametersProblem)
}

/// Which stage's parameters made a challenge unusable, and why.
package enum UIAParametersProblem: Sendable, Hashable {
    /// The `m.login.terms` parameters.
    case terms(TermsParametersProblem)
}

/// Why a browser stage opens: the `m.oauth` URL from params, or the spec fallback page
/// `/_matrix/client/v3/auth/{type}/fallback/web?session=` for `sso`, `recaptcha`, unknown stages and an
/// `m.login.msisdn` stage the operation cannot complete natively (`PhoneStage.fallbackPage`).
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
    /// How the phone stage completes: the fallback page unless the operation can request a phone token
    /// (registration), which then asks for a number and, once a text went out, for its code.
    package let phone: PhoneStage

    /// A context; the phone stage defaults to the fallback page, the one way every operation can complete it.
    package init(
        homeserver: HomeserverURL, user: UserIdentifier, pendingEmail: ThreePidValidation? = nil, phone: PhoneStage = .fallbackPage
    ) {
        self.homeserver = homeserver
        self.user = user
        self.pendingEmail = pendingEmail
        self.phone = phone
    }

    /// This context with the email validation `pending`.
    package func with(pendingEmail pending: ThreePidValidation) -> UIAContext {
        UIAContext(homeserver: homeserver, user: user, pendingEmail: pending, phone: phone)
    }

    /// This context with the phone stage completed as `stage` says.
    package func with(phone stage: PhoneStage) -> UIAContext {
        UIAContext(homeserver: homeserver, user: user, pendingEmail: pendingEmail, phone: stage)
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

    /// What Fabric implements: password, terms, registration token, dummy, `m.oauth`, `m.login.sso`,
    /// reCAPTCHA, email identity and MSISDN (natively where the operation can request a phone token, else in its
    /// fallback page, `UIAContext.phone`), plus the fallback page for unknown types. The signed-out password reset
    /// (FabricAccount's `PasswordReset`) does not use it: it can answer only the identity stage of the medium it
    /// validated, so it looks for a flow of that one stage with a set of its own, where this set would take the
    /// first flow it supports (an email flow for a phone reset, or one that also needs the forgotten password).
    package static let fabric = SupportedAuthStages(
        types: [.password, .terms, .registrationToken, .dummy, .oauth, .sso, .recaptcha, .emailIdentity, .msisdn],
        unknownStages: .fallbackPage)

    /// What a parked account operation's sheet can finish (EI 1.9, ES 1.4.5): `fabric` without
    /// `m.login.email.identity`, whose token request only registration has (`/register/email/requestToken`). The
    /// planner then takes a password, SSO or fallback flow the server also lists, and a challenge whose every flow
    /// needs an email address is unsupported, which ends the operation typed instead of asking for an address it
    /// can never validate. Its phone stage completes in the stage's fallback page (`UIAContext.phone`).
    package static let parkedOperation = SupportedAuthStages(
        types: [.password, .terms, .registrationToken, .dummy, .oauth, .sso, .recaptcha, .msisdn], unknownStages: .fallbackPage)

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
/// of that flow. When that flow still needs `m.login.terms` and the terms parameters are invalid, the step is
/// `invalidParameters` before any stage is answered, so the user never answers a stage of an exchange that must
/// stop. Browser stages cannot signal completion to a native app (the fallback page posts a message
/// to a web opener), so after the browser sheet closes Fabric resubmits with `auth: {session}`; the
/// server's answer is the only completion signal.
package enum UIAPlanner {
    /// The next step for `challenge`.
    package static func next(
        for challenge: UIAChallenge, supported: SupportedAuthStages, context: UIAContext
    ) -> UIANextStep {
        switch plannedStage(of: challenge, supported: supported) {
        case .noFlow:
            return .unsupported(challenge.flows)
        case .invalid(let problem):
            return .invalidParameters(.terms(problem))
        case .stage(let stage):
            return step(for: stage, challenge: challenge, context: context) ?? .unsupported(challenge.flows)
        }
    }

    /// The stage Fabric answers for `challenge` without asking, or `nil` when the next stage needs the user, or when
    /// no flow can be finished or its parameters stop the exchange: `m.login.dummy` (`next`'s `submitDummy`), or
    /// `m.login.terms` whose `policies` object lists no policy (`submitTerms`). An operation that has no `UIAContext`
    /// of its own (EI's identity operations, which leave every other stage to the sheet) answers its automatic stages
    /// with this, so it never parks on a stage there is nothing to ask about.
    package static func automaticAnswer(for challenge: UIAChallenge, supported: SupportedAuthStages) -> UIAStageSubmission? {
        guard case .stage(let stage) = plannedStage(of: challenge, supported: supported) else {
            return nil
        }
        switch stage {
        case .dummy:
            return .dummy
        case .terms:
            guard let policies = try? challenge.params.termsPolicies(), policies.isEmpty else {
                return nil
            }
            return .terms
        case .password, .recaptcha, .sso, .emailIdentity, .msisdn, .registrationToken, .oauth, .unknown:
            return nil
        }
    }

    /// The first remaining stage of the chosen flow, or why there is none: no flow can be finished, or the flow
    /// still needs `m.login.terms` whose parameters are invalid.
    private static func plannedStage(of challenge: UIAChallenge, supported: SupportedAuthStages) -> PlannedStage {
        guard let flow = chosenFlow(of: challenge, supported: supported),
            let stage = flow.stages.first(where: { !challenge.completed.contains($0) })
        else {
            return .noFlow
        }
        if flow.stages.contains(.terms), !challenge.completed.contains(.terms) {
            do throws(TermsParametersProblem) {
                _ = try challenge.params.termsPolicies()
            } catch {
                return .invalid(error)
            }
        }
        return .stage(stage)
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
            do throws(TermsParametersProblem) {
                let policies = try challenge.params.termsPolicies()
                return policies.isEmpty ? .submitTerms : .acceptTerms(policies)
            } catch {
                return .invalidParameters(.terms(error))
            }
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
        case .msisdn:
            switch context.phone {
            case .native: return .collectPhoneNumber
            case .validating(let pending): return .awaitPhoneValidation(pending)
            case .fallbackPage: return fallback(for: stage, challenge: challenge, context: context)
            }
        case .sso, .recaptcha, .unknown:
            return fallback(for: stage, challenge: challenge, context: context)
        }
    }

    /// The fallback page of `stage`, or `nil` without a session to name.
    private static func fallback(for stage: AuthStageType, challenge: UIAChallenge, context: UIAContext) -> UIANextStep? {
        guard let session = challenge.session,
            let url = FallbackPage.url(for: stage, session: session, homeserver: context.homeserver)
        else {
            return nil
        }
        return .completeInBrowser(url, .fallback(stage))
    }
}

/// Where the planner stands on a challenge before it looks at the context.
private enum PlannedStage {
    /// No offered flow can be finished with the supported stages.
    case noFlow
    /// The chosen flow still needs `m.login.terms`, whose parameters have this problem.
    case invalid(TermsParametersProblem)
    /// The chosen flow's first stage the server has not completed.
    case stage(AuthStageType)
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
