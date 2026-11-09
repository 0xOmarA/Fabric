internal import AppKit
internal import FabricAPI
internal import FabricAccount
internal import Foundation
internal import SwiftUI

/// The sheet for one interactive-authentication stage (EI 1.9, ES 1.4.5, DESIGN 3.22.10): the password, the terms, a
/// registration token, an email address or its confirmation, a phone number or its code, in Slack's dialog
/// (`PrefsSheet`, 420 pt, the short form): the stage's title with the close ×, the instruction, the field under its
/// label in Slack's input, the server's rejection of the last attempt as the error line under it, and the footer's
/// Cancel and green primary. The close ×, Cancel and Escape end the exchange with a typed outcome; Return presses the
/// primary. The terms stage shows Slack's checkbox per policy beside a link to the policy in the user's languages, and
/// Continue answers it only once every box is ticked. A browser step's primary is Continue in Browser, which opens its
/// page, then Done once the page is open; the phone code's Resend Code sits at the footer's leading edge.
///
/// ```swift
/// UIAStageView(model: stages)
/// ```
struct UIAStageView: View {
    /// The model whose stage is shown.
    let model: UIAStageModel
    /// The text field of the stage.
    @State private var entry = ""
    /// The country code of the phone stage.
    @State private var country = ""
    /// Why the typed phone number or code could not be sent, until the next attempt.
    @State private var entryProblem: PhoneEntryProblem?

    /// The sheet's width: Slack's dialog in its short form (DESIGN 2.4 `sheetWidth`).
    static let width: CGFloat = 420

    /// The stage, or nothing while no stage waits.
    var body: some View {
        switch model.state {
        case .idle:
            EmptyView()
        case .asking(let request):
            stage(request)
        case .acceptingTerms(let terms):
            stage(terms.request)
        }
    }

    /// The sheet of `request`: its title, its instruction, its control with the rejection of the last attempt under it,
    /// and the buttons. Continue stays disabled on the terms stage until every policy is ticked.
    private func stage(_ request: UIAStageRequest) -> some View {
        PrefsSheet(AuthCopy.stageTitle(request), width: Self.width, leading: resendButton(request.step), close: { model.cancel() }) {
            PrefsText(AuthCopy.stage(request), role: .prefsBody, colour: .fixed(.bodyText))
            input(for: request.step)
            if let rejection = AuthCopy.stageRejection(request) {
                PrefsErrorLine(rejection)
            }
            switch entryProblem {
            case .number(let problem): PrefsErrorLine(AuthCopy.phoneNumberProblem(problem))
            case .code(let problem): PrefsErrorLine(AuthCopy.validationCodeProblem(problem))
            case nil: EmptyView()
            }
        } footer: {
            Button(AuthCopy.cancelButton) { model.cancel() }.buttonStyle(PrefsButtonStyle()).fixedSize()
                .keyboardShortcut(.cancelAction).accessibilityLabel(AuthCopy.cancelButton)
            let primary = Self.primaryTitle(of: request)
            Button(primary) { submit(request) }.buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(primary).disabled(!canContinue(request.step))
        }
    }

    /// Resend Code at the footer's leading edge, on the phone code's page.
    private func resendButton(_ step: UIANextStep) -> AnyView? {
        guard case .awaitPhoneValidation = step else {
            return nil
        }
        return AnyView(
            Button(AuthCopy.resendCodeButton) { model.resendPhoneCode() }.buttonStyle(PrefsButtonStyle()).fixedSize()
                .accessibilityLabel(AuthCopy.resendCodeButton))
    }

    /// Whether Continue answers `step` now: the terms stage only once every policy is ticked.
    private func canContinue(_ step: UIANextStep) -> Bool {
        switch step {
        case .acceptTerms: model.canAcceptTerms
        case .collectPassword, .collectRegistrationToken, .collectEmailAddress, .awaitEmailValidation, .collectPhoneNumber,
            .awaitPhoneValidation, .completeInBrowser, .submitDummy, .submitTerms, .unsupported, .invalidParameters:
            true
        }
    }

    /// The control that collects what `step` asks for, each field under its label in Slack's input.
    @ViewBuilder private func input(for step: UIANextStep) -> some View {
        switch step {
        case .collectPassword:
            labelled(AuthCopy.passwordField) { PrefsSecureInput(AuthCopy.passwordField, text: $entry, content: .password) }
        case .collectRegistrationToken:
            labelled(AuthCopy.tokenField) { PrefsTextInput(AuthCopy.tokenField, text: $entry) }
        case .collectEmailAddress:
            labelled(AuthCopy.emailField) { PrefsTextInput(AuthCopy.emailField, text: $entry) }
        case .collectPhoneNumber:
            labelled(AuthCopy.countryField) { PrefsTextInput(AuthCopy.countryField, text: $country) }
            labelled(AuthCopy.phoneField) { PrefsTextInput(AuthCopy.phoneField, text: $entry) }
        case .awaitPhoneValidation(let pending):
            switch pending.code {
            case .submitURL:
                labelled(AuthCopy.phoneCodeField) { PrefsTextInput(AuthCopy.phoneCodeField, text: $entry) }
            case .serverValidates:
                EmptyView()
            }
        case .acceptTerms(let policies):
            ForEach(Array(policies.enumerated()), id: \.offset) { _, policy in
                policyLine(policy)
            }
        case .awaitEmailValidation, .completeInBrowser, .submitDummy, .submitTerms, .unsupported, .invalidParameters:
            EmptyView()
        }
    }

    /// `field` under its label in `prefsLabel`, as Settings' sheets set them.
    private func labelled(_ label: String, @ViewBuilder field: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            PrefsText(label, role: .prefsLabel, colour: .fixed(.bodyText))
            field()
        }
    }

    /// One policy: Slack's checkbox, and the policy's name in the user's languages as a link to its document.
    private func policyLine(_ policy: TermsPolicy) -> some View {
        let translation = shownTranslation(of: policy)
        let accepted = model.acceptedPolicies.contains(policy.id)
        return HStack(alignment: .top, spacing: PrefsChoiceMark.gap) {
            PrefsChoiceButton(kind: .checkbox, title: translation.name, isOn: accepted) { model.setAccepted(policy.id, !accepted) }
                .frame(width: PrefsChoiceMark.side, height: PrefsChoiceMark.side).padding(.top, PrefsChoiceMark.top)
            Link(destination: translation.url) {
                PrefsText(translation.name, role: .prefsBody, colour: .fixed(.link))
            }
            .padding(.vertical, PrefsChoiceLine.halfLeading)
        }
    }

    /// The translation of `policy` the sheet shows: the one in the user's languages.
    private func shownTranslation(of policy: TermsPolicy) -> TermsTranslation {
        policy.translation(preferring: Locale.preferredLanguages)
    }

    /// The title of the primary button: Continue, or for a browser step Continue in Browser until its page is open
    /// and Done afterwards.
    private static func primaryTitle(of request: UIAStageRequest) -> String {
        guard case .completeInBrowser = request.step else {
            return AuthCopy.continueButton
        }
        switch request.browser {
        case .toOpen, .unconfirmed: return AuthCopy.continueInBrowserButton
        case .opened: return AuthCopy.doneButton
        }
    }

    /// Answers `request` with the entry and clears it; a phone number or code that cannot be sent stays, with its
    /// problem. A browser step opens its page, or once it is open reports the user done.
    private func submit(_ request: UIAStageRequest) {
        entryProblem = nil
        switch request.step {
        case .collectPassword: model.submitPassword(entry)
        case .collectRegistrationToken: model.submitRegistrationToken(entry)
        case .collectEmailAddress: model.submitEmailAddress(entry)
        case .collectPhoneNumber:
            do throws(PhoneNumberError) {
                try model.submitPhoneNumber(country: country, number: entry)
            } catch {
                entryProblem = .number(error)
                return
            }
        case .awaitPhoneValidation(let pending):
            switch pending.code {
            case .submitURL:
                do throws(ValidationCodeError) {
                    try model.submitPhoneCode(entry)
                } catch {
                    entryProblem = .code(error)
                    return
                }
            case .serverValidates: model.confirmPhone()
            }
        case .acceptTerms: model.acceptTerms()
        case .awaitEmailValidation: model.confirmEmail()
        case .completeInBrowser:
            switch request.browser {
            case .toOpen, .unconfirmed: model.openBrowserPage()
            case .opened: model.finishBrowserStep()
            }
        case .submitDummy, .submitTerms, .unsupported, .invalidParameters: model.cancel()
        }
        entry = ""
    }
}

/// Why what the user typed on the phone stage was not sent: the number, or the code of its text message.
private enum PhoneEntryProblem: Equatable {
    /// The number cannot be sent (no two-letter country, nothing typed).
    case number(PhoneNumberError)
    /// The code is empty or longer than the 255 code points a validation code may have.
    case code(ValidationCodeError)
}
