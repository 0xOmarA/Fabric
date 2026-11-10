internal import AppKit
internal import SwiftUI

/// The re-authentication sheet of a soft-logged-out account (ES 1.4.5): every method the server offers, each for
/// the account's own user and device, with the result of the attempt in words. The close × at the top trailing corner
/// and Escape close it in every state, and Cancel closes it while the methods show (DESIGN 3.22.10: "Escape and ×
/// cancel"); closing stops an attempt that runs. So the sheet never holds the window, even on a server that offers no
/// method.
///
/// ```swift
/// ReauthenticationView(model: model) { dismiss() }
/// ```
struct ReauthenticationView: View {
    /// The model whose state is shown.
    let model: ReauthenticationModel
    /// Closes the sheet.
    let close: () -> Void
    /// The password field.
    @State private var password = ""
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The close ×: C67's plain `xmark` cell.
    static var closeSymbol: SymbolUse { SymbolUse(.xmark, 12.5, .semibold) }

    /// One screen per state, under the title and its close ×.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(AuthCopy.reauthTitle)
                    .font(.title2)
                Spacer(minLength: 12)
                closeButton
            }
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

    /// The × that closes the sheet, as Escape does.
    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(nsImage: FabricSymbol.image(Self.closeSymbol) ?? NSImage()).renderingMode(.template)
                .foregroundStyle(Color(nsColor: FabricColor.color(.fixed(.metaText), contrast: contrast)))
                .frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel(FormsCopy.close)
        .help(FormsCopy.close)
    }

    /// The offered methods with the notice of the last attempt, and Cancel.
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
            HStack {
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text(AuthCopy.cancelButton)
                }
                if model.options.password {
                    Button {
                        model.reauthenticate(password: password)
                    } label: {
                        Text(AuthCopy.signInButton)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
                }
            }
        }
    }

    /// Stops an attempt that runs and closes the sheet.
    private func dismiss() {
        model.cancel()
        close()
    }
}
