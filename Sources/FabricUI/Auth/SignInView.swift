internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import Foundation
internal import SwiftUI

/// The sign-in sheet (ES 1.8.1: a SwiftUI form of standard controls): the server, the methods the server offers,
/// the running attempt and the device grant, one screen per `SignInState`.
///
/// ```swift
/// SignInView(model: model)
/// ```
struct SignInView: View {
    /// The model whose state is shown.
    let model: SignInModel
    /// The server field.
    @State private var server = ""
    /// The user name field.
    @State private var user = ""
    /// The password field.
    @State private var password = ""

    /// The screen of the current state.
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            screen
        }
        .padding(24)
        .frame(width: 440)
    }

    /// The screen of the current state.
    @ViewBuilder private var screen: some View {
        switch model.state {
        case .askingServer(let problem):
            serverStep(problem: problem.map(AuthCopy.serverProblem))
        case .discovering:
            BusyRow(text: AuthCopy.discovering, cancelLabel: AuthCopy.cancelButton) { model.cancel() }
        case .confirmingServer(let problem):
            serverStep(problem: AuthCopy.discovery(problem), title: AuthCopy.confirmTitle)
        case .choosing(let options, let notice):
            methods(options, notice: notice)
        case .working(_, let work):
            BusyRow(text: Self.progress(of: work), cancelLabel: work == .creatingAccount ? nil : AuthCopy.cancelButton) { model.cancel() }
        case .showingDeviceGrant(_, let prompt):
            DeviceGrantView(prompt: prompt) { model.cancel() }
        case .registrationRequested:
            BusyRow(text: AuthCopy.registering, cancelLabel: AuthCopy.cancelButton) { model.returnFromRegistration() }
        case .signedIn:
            SuccessRow(text: AuthCopy.creatingAccount)
        }
    }

    /// The server field with the reason the last entry did not work.
    private func serverStep(problem: String?, title: String = AuthCopy.serverTitle) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title2)
            TextField(AuthCopy.serverField, text: $server)
                .accessibilityLabel(AuthCopy.serverField)
                .onSubmit { model.submitServer(server) }
            if let problem {
                NoticeRow(text: problem)
            }
            HStack {
                Spacer()
                Button {
                    model.submitServer(server)
                } label: {
                    Text(AuthCopy.continueButton)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(server.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    /// The methods the server offers, with the notice of the last attempt.
    private func methods(_ options: SignInOptions, notice: SignInNotice?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AuthCopy.serverTitle)
                .font(.title2)
            if options.warnsAboutInsecureConnection {
                NoticeRow(text: AuthCopy.insecureWarning)
            }
            if let notice {
                NoticeRow(text: AuthCopy.notice(notice))
            }
            if options.password {
                passwordFields(options)
            }
            ForEach(Array(options.singleSignOn.enumerated()), id: \.offset) { _, choice in
                Button {
                    model.signIn(singleSignOn: choice)
                } label: {
                    Text(AuthCopy.singleSignOnButton(choice))
                }
            }
            if let oauth = options.oauth {
                oauthButtons(oauth, createsAccounts: options.accountCreation == .oauth)
            }
            Button {
                model.chooseAnotherServer()
            } label: {
                Text(AuthCopy.chooseAnotherServer)
            }
            .buttonStyle(.link)
        }
    }

    /// The user name and password fields with the sign-in button, and the legacy Create Account link where that is the
    /// server's way to create an account.
    private func passwordFields(_ options: SignInOptions) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(AuthCopy.userField, text: $user)
                .accessibilityLabel(AuthCopy.userField)
            SecureField(AuthCopy.passwordField, text: $password)
                .accessibilityLabel(AuthCopy.passwordField)
                .onSubmit { model.signIn(user: user, password: password) }
            Button {
                model.signIn(user: user, password: password)
            } label: {
                Text(AuthCopy.signInButton)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(user.isEmpty || password.isEmpty)
            if options.accountCreation == .legacyRegistration {
                Button {
                    model.requestRegistration()
                } label: {
                    Text(AuthCopy.createAccountButton)
                }
                .buttonStyle(.link)
            }
        }
    }

    /// The OAuth buttons the authorisation server supports; Create Account when `createsAccounts` (the options' way to
    /// create an account is the sign-up page).
    private func oauthButtons(_ offer: OAuthOffer, createsAccounts: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                model.signInWithOAuth(.signIn)
            } label: {
                Text(AuthCopy.browserButton)
            }
            if createsAccounts {
                Button {
                    model.signInWithOAuth(.signUp)
                } label: {
                    Text(AuthCopy.createAccountButton)
                }
            }
            if offer.signsInWithAnotherDevice {
                Button {
                    model.signInWithAnotherDevice()
                } label: {
                    Text(AuthCopy.anotherDeviceButton)
                }
            }
        }
    }

    /// The progress text of a running attempt.
    private static func progress(of work: SignInWork) -> String {
        switch work {
        case .creatingAccount: AuthCopy.creatingAccount
        case .password, .singleSignOn, .oauth, .deviceGrant, .guest: AuthCopy.signingIn
        }
    }
}
