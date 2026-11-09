internal import FabricAPI
internal import FabricAccount
internal import Foundation
internal import SwiftUI

/// The sheet for one interactive-authentication stage (EI 1.9, ES 1.4.5): the password, the terms, a registration
/// token, an email address or its confirmation, a phone number or its code, with the server's rejection of the last
/// attempt shown above the field. Every stage has a cancel button, which ends the exchange with a typed outcome. The
/// terms stage shows a checkbox per policy, labelled with a link to the policy in the user's languages, and Continue
/// answers it only once every box is ticked. A browser step's primary is Continue in Browser, which opens its page,
/// then Done once the page is open.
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

    /// The sheet of `request`: its instruction, the rejection of the last attempt, its control and the buttons.
    /// Continue stays disabled on the terms stage until every policy is ticked.
    @ViewBuilder private func stage(_ request: UIAStageRequest) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AuthCopy.stage(request))
                .fixedSize(horizontal: false, vertical: true)
            if let rejection = AuthCopy.stageRejection(request) {
                NoticeRow(text: rejection)
            }
            switch entryProblem {
            case .number(let problem): NoticeRow(text: AuthCopy.phoneNumberProblem(problem))
            case .code(let problem): NoticeRow(text: AuthCopy.validationCodeProblem(problem))
            case nil: EmptyView()
            }
            input(for: request.step)
            HStack {
                Button {
                    model.cancel()
                } label: {
                    Text(AuthCopy.cancelButton)
                }
                Spacer()
                if case .awaitPhoneValidation = request.step {
                    Button {
                        model.resendPhoneCode()
                    } label: {
                        Text(AuthCopy.resendCodeButton)
                    }
                }
                Button {
                    submit(request)
                } label: {
                    Text(Self.primaryTitle(of: request))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canContinue(request.step))
            }
        }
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

    /// The control that collects what `step` asks for.
    @ViewBuilder private func input(for step: UIANextStep) -> some View {
        switch step {
        case .collectPassword:
            SecureField(AuthCopy.passwordField, text: $entry)
                .accessibilityLabel(AuthCopy.passwordField)
        case .collectRegistrationToken:
            TextField(AuthCopy.tokenField, text: $entry)
                .accessibilityLabel(AuthCopy.tokenField)
        case .collectEmailAddress:
            TextField(AuthCopy.emailField, text: $entry)
                .accessibilityLabel(AuthCopy.emailField)
        case .collectPhoneNumber:
            TextField(AuthCopy.countryField, text: $country)
                .accessibilityLabel(AuthCopy.countryField)
            TextField(AuthCopy.phoneField, text: $entry)
                .accessibilityLabel(AuthCopy.phoneField)
        case .awaitPhoneValidation(let pending):
            switch pending.code {
            case .submitURL:
                TextField(AuthCopy.phoneCodeField, text: $entry)
                    .accessibilityLabel(AuthCopy.phoneCodeField)
            case .serverValidates:
                EmptyView()
            }
        case .acceptTerms(let policies):
            ForEach(Array(policies.enumerated()), id: \.offset) { _, policy in
                Toggle(isOn: acceptance(of: policy)) {
                    policyLink(policy)
                }
                .toggleStyle(PrefsCheckboxToggleStyle(accessibilityTitle: shownTranslation(of: policy).name))
                .accessibilityLabel(shownTranslation(of: policy).name)
            }
        case .awaitEmailValidation, .completeInBrowser, .submitDummy, .submitTerms, .unsupported, .invalidParameters:
            EmptyView()
        }
    }

    /// The tick of `policy`, read from and written to the model.
    private func acceptance(of policy: TermsPolicy) -> Binding<Bool> {
        Binding(
            get: { model.acceptedPolicies.contains(policy.id) },
            set: { model.setAccepted(policy.id, $0) })
    }

    /// The policy's translation in the user's languages as a link to its document.
    private func policyLink(_ policy: TermsPolicy) -> some View {
        let translation = shownTranslation(of: policy)
        return Link(translation.name, destination: translation.url)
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
    /// problem. A
    /// browser step opens its page, or once it is open reports the user done.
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
