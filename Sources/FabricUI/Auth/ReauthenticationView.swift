internal import SwiftUI

/// The re-authentication sheet of a soft-logged-out account (ES 1.4.5): every method the server offers, each for
/// the account's own user and device, with the result of the attempt in words.
///
/// ```swift
/// ReauthenticationView(model: model)
/// ```
struct ReauthenticationView: View {
    /// The model whose state is shown.
    let model: ReauthenticationModel
    /// The password field.
    @State private var password = ""

    /// One screen per state.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AuthCopy.reauthTitle)
                .font(.title2)
            switch model.state {
            case .choosing(let notice):
                choices(notice: notice)
            case .working:
                BusyRow(text: AuthCopy.signingIn, cancelLabel: AuthCopy.cancelButton) { model.cancel() }
            case .resumed:
                SuccessRow(text: AuthCopy.reauthResumed)
            case .deviceReplaced:
                NoticeRow(text: AuthCopy.reauthReplaced)
            case .notNeeded:
                SuccessRow(text: AuthCopy.reauthNotNeeded)
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    /// The offered methods with the notice of the last attempt.
    private func choices(notice: ReauthNotice?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AuthCopy.reauthExplanation)
                .fixedSize(horizontal: false, vertical: true)
            if let notice {
                NoticeRow(text: AuthCopy.reauthNotice(notice))
            }
            if model.options.password {
                SecureField(AuthCopy.passwordField, text: $password)
                    .accessibilityLabel(AuthCopy.passwordField)
                    .onSubmit { model.reauthenticate(password: password) }
                Button {
                    model.reauthenticate(password: password)
                } label: {
                    Text(AuthCopy.signInButton)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty)
            }
            ForEach(Array(model.options.singleSignOn.enumerated()), id: \.offset) { _, choice in
                Button {
                    model.reauthenticate(singleSignOn: choice)
                } label: {
                    Text(AuthCopy.singleSignOnButton(choice))
                }
            }
            if model.options.oauth != nil {
                Button {
                    model.reauthenticateWithOAuth()
                } label: {
                    Text(AuthCopy.browserButton)
                }
            }
        }
    }
}
