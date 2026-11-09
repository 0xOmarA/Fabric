internal import AppKit
internal import SwiftUI

/// The re-authentication sheet of a soft-logged-out account (ES 1.4.5, DESIGN 3.22.10), in Slack's dialog (`PrefsSheet`,
/// 420 pt, the short form): "Sign In Again" with the close ×, the reassurance sentence, every method the server offers
/// (the password field under its label in Slack's input, a bordered button per single sign-on provider and for the
/// browser), each for the account's own user and device, the result of the last attempt as the error line under them,
/// and the footer's Cancel with the green Sign In where the password is offered. While an attempt runs the sheet says so
/// and Cancel stops it; an attempt's end that leaves nothing to do reads its sentence with Done. The close ×, Cancel and
/// Escape stop any attempt and close the sheet (`close`); Return presses Sign In.
///
/// ```swift
/// ReauthenticationView(model: model) { window.closeForm() }
/// ```
struct ReauthenticationView: View {
    /// The model whose state is shown.
    let model: ReauthenticationModel
    /// Closes the sheet.
    let close: () -> Void
    /// The password field.
    @State private var password = ""

    /// The sheet's width: Slack's dialog in its short form (DESIGN 2.4 `sheetWidth`).
    static let width: CGFloat = 420

    /// The sheet of the model's state.
    var body: some View {
        let state = model.state
        PrefsSheet(AuthCopy.reauthTitle, width: Self.width, close: dismiss) {
            content(state)
        } footer: {
            footer(state)
        }
    }

    /// What the sheet says in `state`.
    @ViewBuilder private func content(_ state: ReauthState) -> some View {
        switch state {
        case .choosing(let notice):
            PrefsText(AuthCopy.reauthExplanation, role: .prefsBody, colour: .fixed(.bodyText))
            methods
            if let notice {
                PrefsErrorLine(AuthCopy.reauthNotice(notice))
            }
        case .working:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                PrefsText(AuthCopy.signingIn, role: .prefsBody, colour: .fixed(.bodyText))
            }
        case .resumed:
            PrefsText(AuthCopy.reauthResumed, role: .prefsBody, colour: .fixed(.bodyText))
        case .deviceReplaced:
            PrefsText(AuthCopy.reauthReplaced, role: .prefsBody, colour: .fixed(.bodyText))
        case .notNeeded:
            PrefsText(AuthCopy.reauthNotNeeded, role: .prefsBody, colour: .fixed(.bodyText))
        }
    }

    /// The methods the server offers: the password under its label, then a bordered button per single sign-on provider
    /// and the browser's, each as wide as the sheet's column.
    @ViewBuilder private var methods: some View {
        if model.options.password {
            VStack(alignment: .leading, spacing: 6) {
                PrefsText(AuthCopy.passwordField, role: .prefsLabel, colour: .fixed(.bodyText))
                PrefsSecureInput(AuthCopy.passwordField, text: $password, content: .password)
            }
        }
        ForEach(Array(model.options.singleSignOn.enumerated()), id: \.offset) { _, choice in
            let title = AuthCopy.singleSignOnButton(choice)
            Button { model.reauthenticate(singleSignOn: choice) } label: { Text(title).frame(maxWidth: .infinity) }
                .buttonStyle(PrefsButtonStyle()).accessibilityLabel(title)
        }
        if model.options.oauth != nil {
            Button { model.reauthenticateWithOAuth() } label: { Text(AuthCopy.browserButton).frame(maxWidth: .infinity) }
                .buttonStyle(PrefsButtonStyle()).accessibilityLabel(AuthCopy.browserButton)
        }
    }

    /// The footer of `state`: Cancel and Sign In while the methods show (Sign In where the password is offered, once
    /// one is typed), Cancel while an attempt runs, Done once nothing is left to do.
    @ViewBuilder private func footer(_ state: ReauthState) -> some View {
        switch state {
        case .choosing:
            cancel
            if model.options.password {
                Button(AuthCopy.signInButton) { model.reauthenticate(password: password) }.buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                    .keyboardShortcut(.defaultAction).accessibilityLabel(AuthCopy.signInButton).disabled(password.isEmpty)
            }
        case .working:
            Button(AuthCopy.cancelButton) { model.cancel() }.buttonStyle(PrefsButtonStyle()).fixedSize()
                .keyboardShortcut(.cancelAction).accessibilityLabel(AuthCopy.cancelButton)
        case .resumed, .deviceReplaced, .notNeeded:
            Button(AuthCopy.doneButton, action: close).buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(AuthCopy.doneButton)
        }
    }

    /// Cancel, which closes the sheet.
    private var cancel: some View {
        Button(AuthCopy.cancelButton, action: dismiss).buttonStyle(PrefsButtonStyle()).fixedSize()
            .keyboardShortcut(.cancelAction).accessibilityLabel(AuthCopy.cancelButton)
    }

    /// Stops any attempt and closes the sheet.
    private func dismiss() {
        model.cancel()
        close()
    }
}
