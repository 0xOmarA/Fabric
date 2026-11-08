package import FabricAPI
package import FabricCore

/// The state of one user-interactive authentication exchange (EI 1.9).
///
/// One resumable state machine (`UIAExchange`) serves login, registration, login-token generation and, through
/// the parked intents of other packages, cross-signing reset, device deletion, password change and
/// deactivation. A wrong password re-prompts in `awaitingStage` with the rejection attached; it never abandons
/// a journaled operation (C67).
package enum UIAState: Sendable, Equatable {
    /// The server listed flows; the planner picks the first flow whose stages Fabric supports.
    case challenged(UIAChallenge)
    /// A stage needs user input (password, token, terms, email, phone number or code, a browser page).
    case awaitingStage(UIAStageRequest)
    /// A request is on its way; waiting for the server's answer.
    case submitting(UIAStageKind)
    /// The server accepted; the protected request completed.
    case completed
    /// The user cancelled, no flow can be completed, the server's stage parameters are invalid, or the request
    /// failed; the protected operation returns to its consistent state.
    case abandoned(UIAAbandonment)
}

/// What one stage needs from the user, as the sign-in sheet renders it.
package struct UIAStageRequest: Sendable, Equatable {
    /// The UIA session, when the server named one.
    package let session: UIASessionID?
    /// The planner's step: what to collect or open.
    package let step: UIANextStep
    /// Whether the server rejected the previous attempt of this stage (a wrong password, an invalid token), so
    /// the sheet can say so while it asks again.
    package let previousAttempt: StageError
    /// Where a browser step (`completeInBrowser`) stands in the sheet of a parked operation, which opens the page in
    /// the default browser and waits for the user's Done; `toOpen` for every other step and in sign-in's browser
    /// sheet, whose closing is the completion.
    package let browser: BrowserStepState

    /// A request for `step` in `session`, its browser step (if any) not opened yet unless `browser` says otherwise.
    package init(session: UIASessionID?, step: UIANextStep, previousAttempt: StageError, browser: BrowserStepState = .toOpen) {
        self.session = session
        self.step = step
        self.previousAttempt = previousAttempt
        self.browser = browser
    }

    /// The same request with its browser step at `state`.
    package func with(browser state: BrowserStepState) -> UIAStageRequest {
        UIAStageRequest(session: session, step: step, previousAttempt: previousAttempt, browser: state)
    }
}

/// Where the browser step of a parked operation's sheet stands (DESIGN 3.22.12, ES 1.4.5): the `m.oauth` page or a
/// fallback page cannot tell a native app it finished, so the sheet opens it in the default browser, asks the user to
/// click Done there, and resubmits with the session alone; the server's answer is the only completion signal.
package enum BrowserStepState: Sendable, Equatable {
    /// The page is not open: the sheet offers Continue in Browser.
    case toOpen
    /// The page was opened: the sheet asks the user to finish in the browser and click Done.
    case opened
    /// The user clicked Done and the server still lists the stage: the sheet offers Continue in Browser again and says
    /// the server has not confirmed yet.
    case unconfirmed
}

/// Why a parked operation's authentication can never be finished from its sheet (EI 1.9): asking the user again could
/// change nothing, so the operation ends with this reason instead of looping on the same request.
package enum UIAImpasse: Sendable, Equatable {
    /// No flow the server offers holds only stages the sheet can finish (an email address it cannot validate, a stage
    /// Fabric does not know with no session for its fallback page).
    case unsupported([UIAFlow])
    /// The chosen flow needs a stage whose parameters Fabric cannot show (terms without a version, a translation or a
    /// usable address).
    case invalidParameters(UIAParametersProblem)
    /// The server asked again for a stage Fabric answers on its own (`m.login.dummy`, terms without policies) without
    /// completing anything since.
    case noProgress(AuthStageType)
}

/// What a submission carried.
package enum UIAStageKind: Sendable, Equatable {
    /// The protected request without `auth`, which asks the server for its flows.
    case initialRequest
    /// A stage answer of this type.
    case stage(AuthStageType)
    /// `auth: {session}` alone, after a browser stage the server completes on its own pages.
    case sessionOnly
}

/// Why an exchange ended without completing.
package enum UIAAbandonment: Sendable, Equatable {
    /// The user cancelled a stage.
    case cancelledByUser
    /// No offered flow can be completed by Fabric.
    case unsupported([UIAFlow])
    /// The server sent parameters Fabric cannot show for a stage of the chosen flow (terms without a version, a
    /// translation or a usable address); the spec says the exchange stops with an error presented to the user.
    case invalidParameters(UIAParametersProblem)
    /// The server asked again for an automatic stage Fabric had just submitted, without completing it.
    case noProgress(AuthStageType)
    /// The browser sheet could not be presented or failed.
    case browser(WebAuthFailure)
    /// The protected request failed for a reason other than UIA.
    case failed(NetworkFailure)
}

/// What the user answered to a stage request.
package enum UIAAnswer: Sendable, Equatable {
    /// The account password (`collectPassword`).
    case password(Passphrase)
    /// A registration token (`collectRegistrationToken`).
    case registrationToken(String)
    /// The listed policies were accepted (`acceptTerms`).
    case acceptedTerms
    /// The address to validate (`collectEmailAddress`).
    case emailAddress(String)
    /// The user followed the validation link (`awaitEmailValidation`).
    case emailConfirmed
    /// The number to validate (`collectPhoneNumber`).
    case phoneNumber(PhoneNumber)
    /// The code of the text message as the user typed it (`awaitPhoneValidation` whose code goes to a `submit_url`):
    /// not empty and at most 255 code points, passed on unmodified like every validation code.
    case phoneCode(ValidationCode)
    /// The user followed the text message (`awaitPhoneValidation` whose server validates on its own).
    case phoneConfirmed
    /// Send the text message again (`awaitPhoneValidation`).
    case resendPhoneCode
    /// Open the page of a browser step in the default browser (Continue in Browser, `completeInBrowser`).
    case openBrowserPage
    /// The user finished the browser step's page (Done, `completeInBrowser`): resubmit with the session alone.
    case browserFinished
    /// The user cancelled.
    case cancel
}

/// The sheet that answers stage requests: FabricPresentation's UIA view model in the app, a script in tests.
package protocol UIAResponder: Sendable {
    /// Asks the user for what `request` needs and returns the answer, or `.cancel`.
    func respond(to request: UIAStageRequest) async -> UIAAnswer
}

/// Why an interactive request did not complete.
package enum UIAFailure: Error, Sendable, Equatable {
    /// The exchange was abandoned for this reason.
    case abandoned(UIAAbandonment)
}
