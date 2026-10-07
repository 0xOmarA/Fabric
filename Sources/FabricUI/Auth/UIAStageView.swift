internal import FabricAPI
internal import FabricAccount
internal import Foundation
internal import SwiftUI

/// The sheet for one interactive-authentication stage (EI 1.9, ES 1.4.5): the password, the terms, a registration
/// token, an email address or its confirmation, with the server's rejection of the last attempt shown above the
/// field. Every stage has a cancel button, which ends the exchange with a typed outcome.
///
/// ```swift
/// UIAStageView(model: stages)
/// ```
struct UIAStageView: View {
    /// The model whose stage is shown.
    let model: UIAStageModel
    /// The text field of the stage.
    @State private var entry = ""

    /// The stage, or nothing while no stage waits.
    var body: some View {
        if case .asking(let request) = model.state {
            VStack(alignment: .leading, spacing: 12) {
                Text(AuthCopy.stage(request))
                    .fixedSize(horizontal: false, vertical: true)
                if let rejection = AuthCopy.stageRejection(request) {
                    NoticeRow(text: rejection)
                }
                input(for: request.step)
                HStack {
                    Button {
                        model.cancel()
                    } label: {
                        Text(AuthCopy.cancelButton)
                    }
                    Spacer()
                    Button {
                        submit(request.step)
                    } label: {
                        Text(AuthCopy.continueButton)
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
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
        case .acceptTerms(let policies):
            ForEach(Array(policies.enumerated()), id: \.offset) { _, policy in
                policyLink(policy)
            }
        case .awaitEmailValidation, .completeInBrowser, .submitDummy, .unsupported:
            EmptyView()
        }
    }

    /// The policy's first translation as a link to its document, or its name when the address is unusable.
    @ViewBuilder private func policyLink(_ policy: TermsPolicy) -> some View {
        if let translation = policy.translations.first, let address = URL(string: translation.url) {
            Link(translation.name, destination: address)
        } else {
            Text(policy.translations.first?.name ?? policy.id)
        }
    }

    /// Answers `step` with the entry and clears it.
    private func submit(_ step: UIANextStep) {
        switch step {
        case .collectPassword: model.submitPassword(entry)
        case .collectRegistrationToken: model.submitRegistrationToken(entry)
        case .collectEmailAddress: model.submitEmailAddress(entry)
        case .acceptTerms: model.acceptTerms()
        case .awaitEmailValidation: model.confirmEmail()
        case .completeInBrowser, .submitDummy, .unsupported: model.cancel()
        }
        entry = ""
    }
}
