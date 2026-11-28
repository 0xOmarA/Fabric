package import FabricAPI
package import FabricAccount
package import FabricPresentation
internal import Foundation

/// Where an interactive-authentication stage is drawn (DESIGN 3.22.10, 3.22.12): a page of the sign-in window during
/// registration, whose Back ends the exchange, or the sheet of an account operation, whose Cancel does.
nonisolated package enum SetupStageForm: Sendable, Equatable {
    /// A page of the sign-in window while an account is created on `server`.
    case registration(SetupServer)
    /// The sheet of an operation on an account of `server`, when the window that asked names it.
    case sheet(SetupServer?)

    /// The server the page names, when it is known.
    var server: SetupServer? {
        switch self {
        case .registration(let server): server
        case .sheet(let server): server
        }
    }

    /// How the page is laid out: a sign-in page during registration, a Settings sheet for an operation (V1N-2).
    var layout: SetupLayout {
        switch self {
        case .registration: .centred
        case .sheet: .sheet
        }
    }

    /// What the page shows over its title: the server's tile on a registration page; nothing on a sheet, whose window
    /// already names the account, as every Settings sheet.
    var header: SetupHeader {
        switch self {
        case .registration(let server): .serverTile(server)
        case .sheet: .none
        }
    }
}

/// Why what the user typed on a stage page was not sent, until the next attempt: a field Continue found empty, or a
/// phone number or texted code the stage model refused before sending it.
nonisolated package enum SetupStageProblem: Sendable, Equatable {
    /// Continue found the field empty.
    case unfilled(SetupFieldID)
    /// The number cannot be sent (no country chosen, nothing typed).
    case number(PhoneNumberError)
    /// The code is empty or longer than a validation code may be.
    case code(ValidationCodeError)
}

/// The interactive-authentication stages as pages of the setup window (DESIGN 3.22.12), so a stage looks like every
/// other sign-in step, as Slack's sign-in steps do: the server's tile, a Lato title in sentence case, the body, Slack's
/// 46 pt fields, the full-width aubergine primary under them and the quiet Back or Cancel at the column's foot, on the
/// page's `cardBackground` in light and dark. The password, the registration token, the terms with a checkbox per
/// policy, the email address and its link, the phone number with the region pop-up and the texted code, and a browser
/// step; a refusal of what was typed is drawn in `inputError` under its field, the server's other answers as grey
/// weather lines. Each page is a value worked out from the stage request, so every stage is a page the tests enumerate
/// and render.
///
/// ```swift
/// let page = SetupStagePages.page(request, accepted: [], busy: false, form: .registration(server), problem: nil, context: context)
/// ```
nonisolated package enum SetupStagePages {
    /// The page of `request` with `accepted` ticked on a terms stage; `busy` while the answer is on its way, which draws
    /// the page's primary with Slack's spinner.
    package static func page(
        _ request: UIAStageRequest, accepted: Set<String>, busy: Bool, form: SetupStageForm, problem: SetupStageProblem?, context: SetupContext, flow: StageFlow? = nil
    ) -> SetupPage {
        let stage = content(of: request, accepted: accepted, busy: busy, form: form, problem: problem, context: context, flow: flow)
        var parts = stage.parts
        if busy {
            parts.append(.notice(.status(SetupCopy.checkingCode)))
        }
        let primary = stage.primary.map { busy ? $0.running() : $0 }
        return SetupPage(
            layout: form.layout, header: form.header, title: stage.title, body: stage.body, parts: parts,
            footer: SetupFooter(leading: leading(form: form, busy: busy), trailing: primary), isBusy: busy, refusalShakes: stage.shakes && !busy)
    }

    /// The sheet that checked an answer longer than its limit (fourth audit S-C1): the stage's title, the sentence that
    /// Fabric could not confirm the server received the answer, Try Again (check again) and Cancel (close the sheet).
    package static func unconfirmedPage(_ request: UIAStageRequest, form: SetupStageForm, context: SetupContext) -> SetupPage {
        let stage = page(request, accepted: [], busy: true, form: form, problem: nil, context: context)
        return SetupPage(
            layout: stage.layout, header: stage.header, title: stage.title, parts: [.notice(.refusal(SetupCopy.answerNotConfirmed))],
            footer: SetupFooter(leading: SetupFooterButton(SetupCopy.cancelButton, action: .cancel), trailing: SetupFooterButton(SetupCopy.tryAgain, action: .tryAgain)))
    }

    /// The sheet's page while it waits for the server before any stage was shown.
    package static func waitingPage(form: SetupStageForm) -> SetupPage {
        SetupPage(
            layout: form.layout, header: form.header, title: SetupCopy.confirmItsYouTitle,
            parts: [.notice(.status(SetupCopy.checkingCode))], footer: SetupFooter(leading: leading(form: form, busy: true)), isBusy: true)
    }

    /// The leading button: Back on a registration page, which ends the exchange; Cancel on a sheet, which cannot be
    /// pressed while the answer is on its way, because nothing waits for it then.
    private static func leading(form: SetupStageForm, busy: Bool) -> SetupFooterButton {
        switch form {
        case .registration: SetupFooterButton(SetupCopy.backButton, action: .back)
        case .sheet: SetupFooterButton(SetupCopy.cancelButton, action: .cancel, isEnabled: !busy)
        }
    }

    /// What one stage's page holds besides its header and leading button.
    private struct Stage {
        /// The title.
        let title: String
        /// The body.
        let body: SetupBody?
        /// The parts.
        var parts: [SetupPart]
        /// The primary, absent where nothing can answer the stage.
        let primary: SetupFooterButton?
        /// Whether the refused field shakes: only the server's verdict on a password, a token or a code.
        var shakes = false
    }

    /// The title, body, parts and primary of `request`'s stage.
    private static func content(
        of request: UIAStageRequest, accepted: Set<String>, busy: Bool, form: SetupStageForm, problem: SetupStageProblem?, context: SetupContext, flow: StageFlow?
    ) -> Stage {
        let continues = SetupFooterButton(SetupCopy.continueButton, action: .submitStage)
        let sentence = AuthCopy.stage(request, form: form, flow: flow)
        switch request.step {
        case .collectPassword(let identifier):
            let body: SetupBody = if let flow, flow != .registration, case .user(let account) = identifier {
                .accountDetails(SetupCopy.runs(sentence, emphasising: account))
            } else {
                .plain(sentence)
            }
            var stage = Stage(
                title: SetupCopy.confirmPasswordTitle, body: body,
                parts: [.field(SetupField(.password, placeholder: SetupCopy.passwordPlaceholder, kind: .secure))], primary: continues)
            stage.shakes = typedRefusal(request, into: &stage.parts, unfilled: problem, field: .password, refusal: SetupCopy.passwordRefusal)
            return stage
        case .collectRegistrationToken:
            var stage = Stage(
                title: SetupCopy.registrationTokenTitle, body: .plain(sentence),
                parts: [.field(SetupField(.registrationToken, placeholder: AuthCopy.tokenField))], primary: continues)
            stage.shakes = typedRefusal(
                request, into: &stage.parts, unfilled: problem, field: .registrationToken, refusal: { _ in SetupCopy.registrationTokenRefused })
            return stage
        case .collectEmailAddress:
            var parts: [SetupPart] = [.field(SetupField(.emailAddress, placeholder: SetupCopy.emailAddress))]
            if problem == .unfilled(.emailAddress) {
                parts.append(.notice(.refusal(SetupCopy.enterEmail)))
            } else if let rejection = AuthCopy.stageRejection(request) {
                parts.append(.notice(.weather(rejection, [])))
            }
            return Stage(title: SetupCopy.addEmailTitle, body: .plain(sentence), parts: parts, primary: continues)
        case .awaitEmailValidation:
            return Stage(title: SetupCopy.checkEmail, body: .plain(sentence), parts: weather(request), primary: continues)
        case .collectPhoneNumber:
            var parts: [SetupPart] = [.regionPopUp(context.region), .field(SetupField(.phoneNumber, placeholder: SetupCopy.phoneNumber))]
            switch problem {
            case .number(.numberEmpty)?: parts.append(.notice(.refusal(SetupCopy.enterPhone)))
            case .number(.countryNotTwoLetters)?: parts.append(.notice(.weather(AuthCopy.notice(.phoneRegionNeeded), [])))
            default: parts += weather(request)
            }
            let body = form.server.map { SetupBody.text(SetupCopy.runs(SetupCopy.phoneStageBody($0.name), emphasising: $0.name)) }
            return Stage(title: SetupCopy.addPhoneTitle, body: body ?? .plain(SetupCopy.phoneStageBodyNoServer), parts: parts, primary: continues)
        case .awaitPhoneValidation(let pending):
            return phoneCode(request, pending: pending, problem: problem, busy: busy)
        case .acceptTerms(let policies):
            let parts = policies.enumerated().map { index, policy in
                let translation = policy.translation(preferring: Locale.preferredLanguages)
                return SetupPart.agreement(
                    SetupAgreement(policyName: translation.name, url: translation.url.absoluteString, isAgreed: accepted.contains(policy.id), index: index))
            }
            let complete = policies.allSatisfy { accepted.contains($0.id) }
            let body = form.server.map { SetupBody.text(SetupCopy.runs(SetupCopy.termsBody($0.name), emphasising: $0.name)) }
            return Stage(
                title: SetupCopy.termsTitle, body: body ?? .plain(sentence), parts: parts + weather(request),
                primary: SetupFooterButton(SetupCopy.continueButton, action: .submitStage, isEnabled: complete))
        case .completeInBrowser:
            let title =
                switch request.browser {
                case .toOpen, .unconfirmed: AuthCopy.continueInBrowserButton
                case .opened: AuthCopy.doneButton
                }
            return Stage(
                title: SetupCopy.browserStepTitle, body: .plain(sentence), parts: weather(request),
                primary: SetupFooterButton(title, action: .submitStage))
        case .invalidParameters:
            return Stage(title: SetupCopy.termsTitle, body: nil, parts: [.notice(.weather(sentence, []))], primary: nil)
        case .submitDummy, .submitTerms, .unsupported:
            return Stage(title: SetupCopy.browserStepTitle, body: .plain(sentence), parts: [], primary: continues)
        }
    }

    /// The texted code's page: the code field with Resend Code under it where the code goes to the server's
    /// `submit_url`, or the text message's link alone where the server checks the number itself.
    private static func phoneCode(_ request: UIAStageRequest, pending: PhoneValidation, problem: SetupStageProblem?, busy: Bool) -> Stage {
        let number = pending.number.number
        let body = SetupBody.text(SetupCopy.runs(AuthCopy.stage(request), emphasising: number))
        let resend = SetupLink(SetupCopy.resendCode, action: .resend, isEnabled: !busy)
        switch pending.code {
        case .submitURL:
            var parts: [SetupPart] = [.field(SetupField(.code, placeholder: SetupCopy.codePlaceholder, kind: .code))]
            var shakes = false
            if case .code(let error)? = problem {
                parts.append(.notice(.refusal(AuthCopy.validationCodeProblem(error))))
            } else if case .rejected(.threepidAuthFailed) = request.previousAttempt, let rejection = AuthCopy.stageRejection(request) {
                parts.append(.notice(.refusal(rejection)))
                shakes = true
            } else {
                parts += weather(request)
            }
            parts.append(.trailingLink(resend))
            var stage = Stage(title: SetupCopy.enterTheCode, body: body, parts: parts, primary: SetupFooterButton(SetupCopy.continueButton, action: .submitStage))
            stage.shakes = shakes
            return stage
        case .serverValidates:
            return Stage(
                title: SetupCopy.checkMessagesTitle, body: body, parts: weather(request) + [.centredLink(resend)],
                primary: SetupFooterButton(SetupCopy.continueButton, action: .submitStage))
        }
    }

    /// Appends the refusal under a typed field: the sentence that asks for it when Continue found it empty, or the
    /// sentence `refusal` gives the server's code when it refused what was typed; true when that verdict is about what
    /// was typed and shakes the field (a wrong password or token, never a pause the server asks for or an account it
    /// stopped).
    private static func typedRefusal(
        _ request: UIAStageRequest, into parts: inout [SetupPart], unfilled problem: SetupStageProblem?, field: SetupFieldID,
        refusal: (MatrixErrorKind) -> String
    ) -> Bool {
        if problem == .unfilled(field) {
            parts.append(.notice(.refusal(field == .password ? SetupCopy.enterPassword : SetupCopy.enterRegistrationToken)))
            return false
        }
        guard case .rejected(let kind) = request.previousAttempt else {
            return false
        }
        parts.append(.notice(.refusal(refusal(kind))))
        return SetupCopy.refusesWhatWasTyped(kind)
    }

    /// The server's answer to the last attempt as a grey weather line, when it refused it.
    private static func weather(_ request: UIAStageRequest) -> [SetupPart] {
        AuthCopy.stageRejection(request).map { [.notice(.weather($0, []))] } ?? []
    }
}
