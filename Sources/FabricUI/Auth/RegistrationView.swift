internal import SwiftUI

/// The legacy registration form (ES 1.4.3): name, password and confirmation, with the stage sheet shown over it
/// whenever the server asks for something.
///
/// ```swift
/// RegistrationView(model: model)
/// ```
struct RegistrationView: View {
    /// The model whose state is shown.
    let model: RegistrationModel
    /// The name field.
    @State private var username = ""
    /// The password field.
    @State private var password = ""
    /// The confirmation field.
    @State private var confirmation = ""

    /// The form, the progress or the result.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AuthCopy.registrationTitle)
                .font(.title2)
            switch model.state {
            case .filling(let problem):
                fields(problem: problem)
            case .checkingName:
                BusyRow(text: AuthCopy.checkingName, cancelLabel: AuthCopy.cancelButton) { model.cancel() }
            case .registering:
                registering
            case .creatingAccount:
                BusyRow(text: AuthCopy.creatingAccount, cancelLabel: nil) {}
            case .completed:
                SuccessRow(text: AuthCopy.creatingAccount)
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    /// The fields with the reason the last submission did not go on.
    private func fields(problem: RegistrationProblem?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(AuthCopy.userField, text: $username)
                .accessibilityLabel(AuthCopy.userField)
            SecureField(AuthCopy.passwordField, text: $password)
                .accessibilityLabel(AuthCopy.passwordField)
            SecureField(AuthCopy.confirmationField, text: $confirmation)
                .accessibilityLabel(AuthCopy.confirmationField)
            if let problem {
                NoticeRow(text: AuthCopy.registrationProblem(problem))
            }
            HStack {
                Spacer()
                Button {
                    model.register(username: username, password: password, confirmation: confirmation)
                } label: {
                    Text(AuthCopy.registerButton)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// The running registration: the stage the server asks for, or progress while it works.
    @ViewBuilder private var registering: some View {
        switch model.stages.state {
        case .asking, .acceptingTerms:
            UIAStageView(model: model.stages)
        case .idle:
            BusyRow(text: AuthCopy.registering, cancelLabel: AuthCopy.cancelButton) { model.cancel() }
        }
    }
}
