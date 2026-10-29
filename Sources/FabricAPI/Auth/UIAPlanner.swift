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
    /// A text message went to the number: take the code it carries (`PhoneCodeDestination.submitURL`) or the
    /// user's word that they followed it (`.serverValidates`), or send it again.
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

/// A third-party validation the executor already started: the session whose link the user must click.
package struct ThreePidValidation: Sendable, Hashable {
    /// The session ID the identity server (or homeserver) returned for the token request.
    package let sid: String
    /// The client secret sent with the token request.
    package let clientSecret: String

    /// A pending validation.
    package init(sid: String, clientSecret: String) {
        self.sid = sid
        self.clientSecret = clientSecret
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
    /// fallback page, `UIAContext.phone`), plus the fallback page for unknown types.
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
        guard let flow = chosenFlow(of: challenge, supported: supported),
            let stage = flow.stages.first(where: { !challenge.completed.contains($0) })
        else {
            return .unsupported(challenge.flows)
        }
        if flow.stages.contains(.terms), !challenge.completed.contains(.terms) {
            do throws(TermsParametersProblem) {
                _ = try challenge.params.termsPolicies()
            } catch {
                return .invalidParameters(.terms(error))
            }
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
