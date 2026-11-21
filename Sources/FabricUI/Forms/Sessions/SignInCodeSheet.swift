internal import AppKit
internal import FabricComponents
internal import FabricPresentation
internal import Foundation
package import SwiftUI

/// Presents the eligible account's code without persisting the token in view state.
@MainActor
package struct SignInCodePresentation {
    /// The account that issued the code.
    package let account: String
    /// The existing clocked issuer and authentication model.
    package let model: LoginTokenModel
    /// Copies only on request, through the composition's secret-copy service.
    package let copy: (String) -> Void
    /// Announces expiry milestones, through the composition's accessibility service.
    package let announce: (String) -> Void

    /// The supplied account, issuer and local actions.
    package init(account: String, model: LoginTokenModel, copy: @escaping (String) -> Void, announce: @escaping (String) -> Void) {
        self.account = account
        self.model = model
        self.copy = copy
        self.announce = announce
    }
}

/// The action shared by the Devices list and its gallery.
struct DeviceSignInCodeAction: View {
    /// Starts the existing model's flow.
    let open: () -> Void

    /// The standard Settings action, at its natural width.
    var body: some View {
        Button(SignInCodeWords.open, action: open).buttonStyle(PrefsButtonStyle()).fixedSize()
            .accessibilityLabel(SignInCodeWords.open)
    }
}

/// The 440 pt producer sheet of DESIGN 3.14.14.
package struct SignInCodeSheet: View {
    /// Its issuing account, state and actions.
    let presentation: SignInCodePresentation
    /// Dismisses the presentation and clears its token.
    let close: () -> Void
    /// Copy is the first keyboard stop while a code can be copied.
    @FocusState private var copyFocused: Bool
    /// The window's appearance override.
    @Environment(\.fabricContrast) private var contrast
    /// Announcement state lives with this visible sheet, not with the token.
    @State private var warned = false
    /// Whether the expiration announcement was made.
    @State private var announcedExpiry = false

    /// The issued code or result of trying to get one.
    package init(_ presentation: SignInCodePresentation, close: @escaping () -> Void) {
        self.presentation = presentation
        self.close = close
    }

    /// The account name remains visible in every outcome of the code request.
    package var body: some View {
        let state = presentation.model.state
        FormSheet(SignInCodeWords.title, size: .signInCode, close: close) {
            PrefsText(SignInCodeWords.account(presentation.account), role: .prefsDescription, colour: .fixed(.metaText))
            result(state)
        } footer: {
            Button(AccountFormCopy.done, action: close).buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(AccountFormCopy.done)
        }
        .onAppear {
            copyFocused = isShowingCode(state.activity)
            announce(state.activity)
        }
        .onChange(of: state.activity) { old, current in
            if isShowingCode(current), !isShowingCode(old) {
                copyFocused = true
            }
            announce(current)
        }
    }

    /// The card expires in place. A rate-limited request still names its next action.
    @ViewBuilder private func result(_ state: LoginTokenState) -> some View {
        switch state.activity {
        case .showing(let token, let remaining):
            SecretCodeCard(
                code: token.revealForDisplay(),
                fill: Color(nsColor: FabricColor.color(.fixed(.prefsEmptyFill), contrast: contrast)),
                ink: Color(nsColor: FabricColor.color(.fixed(.bodyText), contrast: contrast))
            ) {
                Button(SignInCodeWords.copy) {
                    if case .showing(let current, _) = presentation.model.state.activity {
                        presentation.copy(current.revealForDisplay())
                    }
                }
                .buttonStyle(PrefsButtonStyle()).focused($copyFocused).fixedSize().accessibilityLabel(SignInCodeWords.copy)
            }
            PrefsText(SignInCodeWords.instructions, role: .prefsLabel, colour: .fixed(.bodyText))
            PrefsStatusLine(SignInCodeWords.expiry(remaining))
        case .expired:
            PrefsStatusLine(SignInCodeWords.expired)
            renew(enabled: state.availability == .available)
        case .rateLimited(let remaining):
            PrefsStatusLine(SignInCodeWords.retry(remaining))
            renew(enabled: false)
        case .failed(let failure):
            PrefsStatusLine(SignInCodeWords.failure(failure))
            renew(enabled: state.availability == .available)
        case .idle:
            renew(enabled: state.availability == .available)
        case .authenticating:
            PrefsStatusLine(SignInCodeWords.authenticating)
        }
    }

    /// The same issuer runs the server's next authentication stage.
    private func renew(enabled: Bool) -> some View {
        Button(SignInCodeWords.renew) { presentation.model.generate() }
            .buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(SignInCodeWords.renew).disabled(!enabled)
    }

    /// Whether there is still a token to copy.
    private func isShowingCode(_ activity: LoginTokenActivity) -> Bool {
        if case .showing = activity { true } else { false }
    }

    /// Announces once at thirty seconds and once at expiration, without announcing each tick.
    private func announce(_ activity: LoginTokenActivity) {
        switch activity {
        case .showing(_, let remaining) where remaining <= .seconds(30) && !warned:
            warned = true
            presentation.announce(SignInCodeWords.expiryWarning(remaining))
        case .expired where !announcedExpiry:
            announcedExpiry = true
            presentation.announce(SignInCodeWords.expired)
        default: break
        }
    }
}

/// Text for the account that is producing a code, independently of the sign-in page that consumes it.
nonisolated package enum SignInCodeWords {
    /// The eligible Devices pane action.
    package static let open = "Get Sign-In Code…"
    /// The sheet's title.
    package static let title = "Sign-In Code"
    /// The instruction under the one-time token.
    package static let instructions = "Use this code once to sign in on another device. Anyone with it can sign in as you."
    /// The local copy action.
    package static let copy = "Copy"
    /// The renewal action.
    package static let renew = "Get New Code"
    /// The expired code is no longer available.
    package static let expired = "This code has expired."
    /// The one countdown announcement.
    package static func expiryWarning(_ remaining: Duration) -> String {
        "The sign-in code expires in \(interval(remaining))."
    }
    /// While the server is preparing a result.
    package static let authenticating = "Getting a sign-in code…"

    /// The user ID that the code authenticates.
    package static func account(_ user: String) -> String { "For \(user)" }

    /// The expiry caption.
    package static func expiry(_ remaining: Duration) -> String { "Expires in \(interval(remaining))" }

    /// The server's temporary rate limit.
    package static func retry(_ remaining: Duration) -> String { "Try again in \(interval(remaining))." }

    /// A failure of the server request after authentication.
    package static func failure(_ failure: LoginTokenFailure) -> String {
        switch failure {
        case .authenticationAbandoned: "Fabric couldn't finish authenticating this account."
        case .refused(let kind): AuthCopy.connection(.refused(kind))
        case .connection(let notice): AuthCopy.connection(notice)
        }
    }

    /// A rounded-up interval in seconds up to a minute, then in minutes.
    private static func interval(_ remaining: Duration) -> String {
        let parts = remaining.components
        let seconds = max(1, parts.seconds + (parts.attoseconds > 0 ? 1 : 0))
        if remaining < .seconds(60) {
            return seconds == 1 ? "a second" : "\(seconds) seconds"
        }
        let minutes = seconds / 60 + (seconds % 60 > 0 ? 1 : 0)
        return minutes == 1 ? "a minute" : "\(minutes) minutes"
    }
}
