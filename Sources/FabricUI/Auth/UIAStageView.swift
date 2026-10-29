internal import FabricAPI
internal import FabricAccount
internal import Foundation
internal import SwiftUI

/// The sheet for one interactive-authentication stage (EI 1.9, ES 1.4.5): the password, the terms, a registration
/// token, an email address or its confirmation, a phone number or its code, with the server's rejection of the last
/// attempt shown above the field. Every stage has a cancel button, which ends the exchange with a typed outcome. The
/// terms stage shows a checkbox per policy, labelled with a link to the policy in the user's languages, and Continue
/// answers it only once every box is ticked.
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
    /// Why the typed phone number could not be sent, until the next attempt.
    @State private var phoneProblem: PhoneNumberError?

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
            if let phoneProblem {
                NoticeRow(text: AuthCopy.phoneNumberProblem(phoneProblem))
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
                    submit(request.step)
                } label: {
                    Text(AuthCopy.continueButton)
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
            .awaitPhoneValidation, .completeInBrowser, .submitDummy, .unsupported, .invalidParameters:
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
                .accessibilityLabel(shownTranslation(of: policy).name)
            }
        case .awaitEmailValidation, .completeInBrowser, .submitDummy, .unsupported, .invalidParameters:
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

    /// Answers `step` with the entry and clears it; a phone number that cannot be sent stays, with its problem.
    private func submit(_ step: UIANextStep) {
        phoneProblem = nil
        switch step {
        case .collectPassword: model.submitPassword(entry)
        case .collectRegistrationToken: model.submitRegistrationToken(entry)
        case .collectEmailAddress: model.submitEmailAddress(entry)
        case .collectPhoneNumber:
            do throws(PhoneNumberError) {
                try model.submitPhoneNumber(country: country, number: entry)
            } catch {
                phoneProblem = error
                return
            }
        case .awaitPhoneValidation(let pending):
            switch pending.code {
            case .submitURL: model.submitPhoneCode(entry)
            case .serverValidates: model.confirmPhone()
            }
        case .acceptTerms: model.acceptTerms()
        case .awaitEmailValidation: model.confirmEmail()
        case .completeInBrowser, .submitDummy, .unsupported, .invalidParameters: model.cancel()
        }
        entry = ""
    }
}
