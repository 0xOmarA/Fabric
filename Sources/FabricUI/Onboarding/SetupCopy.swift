package import FabricAPI
package import FabricAccount
package import FabricPresentation
internal import FabricStrings
internal import Foundation

/// The words of the setup window's revision 3 pages (DESIGN 3.22, 3.23) that `AuthCopy` does not already hold: page
/// titles and bodies, the method page's links, the notice slot's sentences and the first-run pages.
///
/// Every sentence is chosen by a typed value, and user text (a server name, an address, a Matrix ID) is only ever an
/// argument, which the page's body emphasises (`SetupCopy.runs(_:emphasising:)`).
///
/// ```swift
/// SetupCopy.signInTo("example.org")   // "Sign in to example.org"
/// ```
nonisolated package enum SetupCopy {
    /// Step 1's title (`Localization/en.strings`, in the user's language, as are the three below).
    package static var signInTitle: String { L10n.setupSignInTitle() }
    /// Step 1's body.
    package static var serverBody: String { L10n.setupServerBody() }
    /// Step 1's field.
    package static var serverPlaceholder: String { L10n.setupServerPlaceholder() }
    /// The footer's primary on most pages.
    package static var continueButton: String { L10n.setupContinue() }
    /// The footer's leading button on later pages.
    package static let backButton = "Back"
    /// The footer's leading button while a request runs, and on step 1 opened by Add Account….
    package static let cancelButton = "Cancel"
    /// The callout's Use Anyway.
    package static let useAnyway = "Use Anyway"
    /// The callout's Change.
    package static let change = "Change"
    /// Try Again, where the same request can work.
    package static let tryAgain = "Try Again"
    /// A sheet that checked an answer longer than its limit (S-C1).
    package static let answerNotConfirmed = "Fabric couldn't confirm that the server accepted your answer. Choose Try Again to keep checking, or Cancel to close this."
    /// The region pop-up's accessibility label.
    package static let regionLabel = "Country or Region"
    /// The region pop-up's title while no region is chosen (a Mac whose locale names none).
    package static let chooseRegion = "Choose a Country or Region"
    /// The user limit's link: it opens a page and asks nothing more, so no ellipsis (3.22.13).
    package static let learnMore = "Learn More"
    /// The status line while the server is looked up.
    package static func lookingUp(_ server: String) -> String {
        "Looking up \(server)…"
    }
    /// Discovery failed: Fabric cannot tell a typo from a server that is down, so a weather line.
    package static func noServer(_ server: String) -> String {
        "Couldn't find a Matrix server at \(server)."
    }
    /// Offline on step 1.
    package static let offline = "You're offline. Connect to the internet to sign in."
    /// The `confirmingServer` callout for a `.well-known` FAIL_PROMPT.
    package static func settingsUnavailable(_ server: String) -> String {
        "\(server) couldn't share its server settings right now."
    }
    /// The callout for an identity server Fabric cannot use; the spec stops the sign-in, so Change only.
    package static func identityServerUnusable(_ server: String) -> String {
        "\(server) recommends an identity server Fabric can't use."
    }

    /// The method page's title.
    package static func signInTo(_ server: String) -> String {
        "Sign in to \(server)"
    }
    /// The account field (Apple Account's "Email or Phone Number").
    package static let accountPlaceholder = "Matrix ID, Email or Phone Number"
    /// The password field.
    package static let passwordPlaceholder = "Password"
    /// Forgot Password?.
    package static let forgotPassword = "Forgot password?"
    /// The divider's word, lowercase (2.2: no all-caps).
    package static let or = "or"
    /// The OAuth method's label.
    package static func continueWith(_ server: String) -> String {
        "Continue with \(server)"
    }
    /// The SSO redirect's label on an `oauth_aware_preferred` server without OAuth metadata (the spec's MAY).
    package static let continueInBrowser = "Continue"
    /// The device grant method.
    package static let anotherDevice = "Sign In with Another Device…"
    /// Create Account…'s lead-in, static text before the link.
    package static func newTo(_ server: String) -> String {
        "New to \(server)?"
    }
    /// Create Account…, the link.
    package static let createAccount = "Create Account…"
    /// The pull-down holding the uncommon ways in.
    package static let otherOptions = "Other Sign-In Options"
    /// Use a Sign-In Code….
    package static let useSignInCode = "Use a Sign-In Code…"
    /// Continue as Guest….
    package static let continueAsGuest = "Continue as Guest…"
    /// A probe waits: the line under the disabled link, also its VoiceOver hint.
    package static func checking(_ server: String) -> String {
        "Checking with \(server)…"
    }
    /// A probe gave up after three retries: a weather line.
    package static func didNotAnswer(_ server: String) -> String {
        "\(server) didn't answer. Go back and continue to try again."
    }
    /// The wrong password, on a page whose step 1 gave a Matrix ID.
    package static let wrongPassword = "The password is incorrect."
    /// A password stage refused because of too many tries.
    package static let tooManyPasswordTries = "Too many tries. Wait a moment, then try again."
    /// A password stage refused because the account was deactivated.
    package static let accountDeactivated = "This account has been deactivated."
    /// A password stage refused because the account is locked.
    package static let accountLocked = "This account is locked. Your server's administrator can unlock it."
    /// A password stage refused because the account is suspended.
    package static let accountSuspended = "This account is suspended. It can't make this change now."
    /// A password stage refused for any other reason.
    package static let passwordNotAccepted = "The server didn't accept that. Try again."

    /// What a refused password stage says, by the server's code (fourth audit S-C2): only `M_FORBIDDEN` is a wrong
    /// password; a pause, an account the server stopped and anything else get their own sentence.
    package static func passwordRefusal(_ kind: MatrixErrorKind) -> String {
        switch kind {
        case .forbidden: wrongPassword
        case .limitExceeded: tooManyPasswordTries
        case .userDeactivated: accountDeactivated
        case .userLocked: accountLocked
        case .userSuspended: accountSuspended
        default: passwordNotAccepted
        }
    }

    /// Whether the refusal `kind` is about what was typed, so the field shakes: a wrong password or token.
    package static func refusesWhatWasTyped(_ kind: MatrixErrorKind) -> Bool {
        switch kind {
        case .forbidden, .unauthorized: true
        default: false
        }
    }
    /// The wrong password, on a page with the account field.
    package static let wrongAccountOrPassword = "The account or password is incorrect."
    /// Continue over an empty account field.
    package static let enterAccount = "Enter your Matrix ID, email or phone number."
    /// Continue over an empty password field.
    package static let enterPassword = "Enter your password."
    /// The hint after a refused number without "+": a user name of digits is typed as a full Matrix ID.
    package static func numericNameHint(_ hint: UserNameHint) -> String {
        "If \(hint.entry) is your user name, enter \(hint.matrixID) instead."
    }
    /// The line in Forgot Password?'s place after a refused password on a server without a reset.
    package static func resetContact(_ server: String) -> String {
        "To reset your password, contact \(server)'s administrator."
    }
    /// `M_USER_LIMIT_EXCEEDED` refusing a sign-in.
    package static func userLimit(_ server: String) -> String {
        "Your account on \(server) has reached a limit."
    }
    /// The limit's second sentence when `can_upgrade` is true.
    package static func userLimitUpgrade(_ server: String) -> String {
        "\(server) may let you raise this limit."
    }
    /// `M_USER_LIMIT_EXCEEDED` refusing a registration: no account exists yet.
    package static func cannotCreateAccounts(_ server: String) -> String {
        "\(server) can't create more accounts right now."
    }
    /// The browser sheet is open.
    package static let continueInTheBrowser = "Continue in the browser."
    /// Sign In Again: the server accepted, and Fabric checks that the session is still this Mac's device.
    package static let checkingDevice = "Checking that this is still your Mac's session…"
    /// The browser handed back and the sign-in's last requests run.
    package static let finishingSignIn = "Finishing sign-in…"
    /// One of those requests failed for a reason that can pass and goes again.
    package static func finishingAgain(_ server: String) -> String {
        "Couldn't reach \(server). Trying again…"
    }

    /// Use a Sign-In Code…'s title.
    package static let signInCodeTitle = "Enter sign-in code"
    /// Its body, the server emphasised.
    package static func signInCodeBody(_ server: String) -> String {
        "Enter the code from a device where you're signed in to \(server)."
    }
    /// A refused code.
    package static let signInCodeRefused = "This code is incorrect or has expired."
    /// Continue over an empty sign-in code.
    package static let enterSignInCode = "Enter the sign-in code."
    /// The terms row's checkbox, before the policy's name.
    package static let agreePrefix = "I agree to the"

    /// An interactive-authentication stage's title (DESIGN 3.22.12): the password.
    package static let confirmPasswordTitle = "Confirm your password"
    /// The registration token's title.
    package static let registrationTokenTitle = "Enter your registration token"
    /// A refused registration token.
    package static let registrationTokenRefused = "This token is incorrect or has expired."
    /// Continue over an empty registration token.
    package static let enterRegistrationToken = "Enter the registration token."
    /// The terms stage's title.
    package static let termsTitle = "Terms and conditions"
    /// The terms stage's body during registration, the server emphasised.
    package static func termsBody(_ server: String) -> String {
        "\(server) asks you to agree to these before creating your account."
    }
    /// The email stage's title.
    package static let addEmailTitle = "Add an email address"
    /// The phone stage's title.
    package static let addPhoneTitle = "Add a phone number"
    /// The phone stage's body, the server emphasised.
    package static func phoneStageBody(_ server: String) -> String {
        "\(server) will send a code by text message."
    }
    /// The phone stage's body when the sheet does not know the server.
    package static let phoneStageBodyNoServer = "Your server will send a code by text message."
    /// The texted link's title, when the server checks the number itself.
    package static let checkMessagesTitle = "Check your messages"
    /// A browser step's title.
    package static let browserStepTitle = "Continue in your browser"
    /// The sheet's title while it waits for the server and has shown no stage yet.
    package static let confirmItsYouTitle = "Confirm it's you"

    /// The guest page's title.
    package static let guestTitle = "Join as a guest"
    /// The guest page's two sentences.
    package static let guestBody =
        "A guest can read and join rooms that allow guests, without a password. It lives only on this Mac and can't be signed into again once removed."
    /// The guest page's field.
    package static let guestNamePlaceholder = "Name (optional)"
    /// A server that refuses guests.
    package static func guestsRefused(_ server: String) -> String {
        "\(server) doesn't allow guests."
    }

    /// The device grant page's title.
    package static let deviceGrantTitle = "Sign in with another device"
    /// The device grant page's body.
    package static let deviceGrantBody = "Scan with a device where you're signed in"
    /// Visible only while a short device sign-in needs scrolling.
    static let deviceGrantScrollHint = "Scroll to see the code and its entry address"
    /// The device grant's status line.
    package static let waiting = "Waiting…"
    /// The QR code's VoiceOver label.
    /// What VoiceOver says about the device grant's picture: what it is and the address where the code is typed.
    package static func qrLabel(_ address: String) -> String {
        "Sign-in QR code. Or enter the code at \(address)"
    }
    /// The line under the device grant's code: where to type it on a device without a camera (RFC 8628 3.3).
    package static func deviceGrantAddress(_ address: String) -> String {
        "Or enter the code at \(address)"
    }
    /// The account exists and its store is being written.
    package static let settingUp = "Setting up your account…"

    /// The Create Account page's title.
    package static let createAccountTitle = "Create account"
    /// The Create Account page's body.
    package static func createAccountBody(_ server: String) -> String {
        "Choose a name and password for your account on \(server)."
    }
    /// The user name field.
    package static let userNamePlaceholder = "User Name"
    /// The second new-password field.
    package static let verifyPasswordPlaceholder = "Verify Password"
    /// The help line under a new password (the spec's SHOULD).
    package static let passwordHelp = "Use at least 8 characters with upper- and lower-case letters, a number and a symbol."
    /// Verify Password differs.
    package static let passwordsDiffer = "The passwords don't match."
    /// The server's `M_WEAK_PASSWORD`.
    package static func weakPassword(_ server: String) -> String {
        "\(server) says this password is too weak."
    }

    /// The parts a new password misses, as one or two sentences: "Use at least 8 characters." and "Add a number and a
    /// symbol."
    package static func unmet(_ shortfall: PasswordShortfall) -> String {
        let unmet = shortfall.unmet
        var sentences: [String] = []
        if unmet.contains(.minimumLength) {
            sentences.append("Use at least \(PasswordStrength.minimumLength) characters.")
        }
        let kinds = unmet.compactMap { requirement -> String? in
            switch requirement {
            case .minimumLength: nil
            case .uppercaseLetter: "an upper-case letter"
            case .lowercaseLetter: "a lower-case letter"
            case .digit: "a number"
            case .symbol: "a symbol"
            }
        }
        if let last = kinds.last {
            let list = kinds.count > 1 ? "\(kinds.dropLast().joined(separator: ", ")) and \(last)" : last
            sentences.append("Add \(list).")
        }
        return sentences.joined(separator: " ")
    }

    /// Forgot Password?'s step 1 title.
    package static let resetTitle = "Reset your password"
    /// The email field.
    package static let emailAddress = "Email Address"
    /// The phone field.
    package static let phoneNumber = "Phone Number"
    /// The field taking either.
    package static let emailOrPhone = "Email or Phone Number"
    /// Step 1's body for email only.
    package static func resetEmailBody(_ server: String) -> String {
        "Enter the email address on your account at \(server)."
    }
    /// Step 1's body for phone only.
    package static func resetPhoneBody(_ server: String) -> String {
        "Enter the phone number on your account at \(server)."
    }
    /// Step 1's body for both.
    package static func resetEitherBody(_ server: String) -> String {
        "Enter the email address or phone number on your account at \(server)."
    }
    /// The status line while the email or text is sent.
    package static let sending = "Sending…"
    /// Text that is not an email address.
    package static let enterEmail = "Enter an email address."
    /// Text that is not a phone number.
    package static let enterPhone = "Enter a phone number."
    /// `M_THREEPID_NOT_FOUND`.
    package static func noAccountWithAddress(_ server: String) -> String {
        "\(server) has no account with that address."
    }
    /// `M_THREEPID_DENIED` for an email address.
    package static func refusesEmail(_ server: String) -> String {
        "\(server) doesn't accept this email address."
    }
    /// `M_THREEPID_DENIED` for a phone number.
    package static func refusesPhone(_ server: String) -> String {
        "\(server) doesn't accept this phone number."
    }
    /// The reset's fallback when the server's flows changed after the probe.
    package static func resetNotOffered(_ server: String) -> String {
        "\(server) doesn't offer password reset. Contact your server's administrator."
    }
    /// Step 2's title for a code.
    package static let enterTheCode = "Enter the code"
    /// Step 2's title for an email's link.
    package static let checkEmail = "Check your email"
    /// Step 2's body for a code; it promises no account.
    package static func sentCode(_ server: String, to address: String) -> String {
        "If \(server) has an account with \(address), it sent a code there."
    }
    /// Step 2's body for a text message's link.
    package static func sentText(_ server: String, to address: String) -> String {
        "If \(server) has an account with \(address), it sent a text message there. Follow its link, then click Continue."
    }
    /// Step 2's body for an email's link.
    package static func sentLink(_ server: String, to address: String) -> String {
        "If \(server) has an account with \(address), it sent a link there. Open the link, then click Continue."
    }
    /// The code field.
    package static let codePlaceholder = "Code"
    /// A wrong code.
    package static let wrongCode = "That code isn't right."
    /// Resend Code.
    package static let resendCode = "Resend Code"
    /// Resend Email.
    package static let resendEmail = "Resend Email"
    /// The status line while the code is checked.
    package static let checkingCode = "Checking…"
    /// The server still refuses the email's stage.
    package static let openLinkFirst = "Open the link in the email first."
    /// The reset's session ended.
    package static let resetSessionExpired = "This reset expired. Go back and start again."
    /// The reset's session ended, back on its first page.
    package static let resetExpired = "That reset expired. Click Continue to send a new one."
    /// A new reset session replaced one whose code was sent: that code no longer works.
    package static let earlierCodeNoLongerWorks = "A code sent earlier no longer works. Use the one just sent."
    /// A new reset session replaced one whose link was sent: that email's (or text's) link no longer works.
    package static func earlierLinkNoLongerWorks(_ contact: ResetContact) -> String {
        switch contact {
        case .email: "An email sent earlier no longer works. Use the newest one."
        case .phone: "A text sent earlier no longer works. Use the newest one."
        }
    }
    /// The password change's answer was lost after the request left: the password may already be changed.
    package static let resetAnswerLost =
        "Fabric didn't hear back from the server, so your password may already be changed. Try signing in with the new one, or click Continue to change it again."
    /// The link that checks the new password by signing in.
    package static let signInWithNewPassword = "Sign In with the New Password"
    /// The server asked for the code to go to a host it does not run, so nothing was sent.
    package static func resetUntrustedServer(_ server: String) -> String {
        "\(server) asked Fabric to send the code to another server, so nothing was sent."
    }
    /// The server still refuses the text message's stage.
    package static let openTextLinkFirst = "Open the link in the text message first."
    /// The new password field is empty.
    package static let enterNewPassword = "Enter a new password."
    /// Too many tries.
    package static func resetTooManyAttempts(_ server: String) -> String {
        "\(server) asks you to wait before trying again."
    }
    /// Step 3's title.
    package static let newPasswordTitle = "Choose a new password"
    /// The first new-password field.
    package static let newPasswordPlaceholder = "New Password"
    /// The checkbox under the new password (3.24.2's wording).
    package static let signOutOthers = "Sign out of your other devices"
    /// Under "Sign out of your other devices" while it is checked: what signing them out loses.
    package static let signOutOthersLosesKeys = "Encryption keys that only those devices hold go with them: messages only they could read stay unreadable here."
    /// The status line while the password is changed.
    package static let changingPassword = "Changing your password…"
    /// Step 4's title.
    package static let passwordChanged = "Your password was changed."
    /// Step 4's primary.
    package static let signIn = "Sign In"

    /// "Step 1 of 3" (3.23), read after the title by VoiceOver.
    package static func step(_ number: Int, of count: Int) -> String {
        "Step \(number) of \(count)"
    }
    /// Verify This Mac's title.
    package static let verifyTitle = "Verify this Mac"
    /// Verify This Mac's body.
    package static let verifyBody =
        "Confirm it's you so this Mac can read your encrypted messages. If you skip this for now, people whose apps hide messages from unverified devices won't see what you send from this Mac until you verify it."
    /// Verify This Mac's first method.
    package static let useAnotherDevice = "Use Another Device"
    /// Verify This Mac's second method.
    package static let useRecoveryKey = "Use Recovery Key"
    /// Verify This Mac's leading footer button.
    package static let skipForNow = "Skip for Now"
    /// Status while the account records that the recovery key has been saved.
    package static let recordingSavedKey = "Recording that you saved the recovery key…"
    /// Why the confirmation did not start while another security action runs.
    package static let securityActionInProgress = "Another security action is in progress. Try again when it finishes."
    /// Keep Your Messages Safe's title.
    package static let keepSafeTitle = "Keep your messages safe"
    /// Keep Your Messages Safe's body.
    package static let keepSafeBody = "Save your recovery key. It lets you read your messages on a new device if you lose this Mac."
    /// The field asking for the recovery key's last group.
    package static let lastGroupPlaceholder = "Last Group of the Key"
    /// The line over that field, which stays while it holds what was typed (V1N-10: once typed into, nothing on the page
    /// said what the field was for).
    package static let lastGroupLine = "To show you saved it, type the last group of the key, its final four characters."

    /// Under the recovery key once Save to File… wrote it, flushed it to disk and read it back equal.
    package static func recoveryKeySaved(to name: String) -> String {
        "Saved to \u{201C}\(name)\u{201D}. Keep the file somewhere other than this Mac."
    }

    /// Under the recovery key when Save to File… failed: the key stays on the page.
    package static func recoveryKeyNotSaved(to name: String) -> String {
        "Fabric couldn't save your recovery key to \u{201C}\(name)\u{201D}. Choose another place, or copy the key."
    }
    /// The recovery key's Copy.
    package static let copyKey = "Copy"
    /// The recovery key's Save to File….
    package static let saveKey = "Save to File…"
    /// The recovery key's VoiceOver label.
    package static let recoveryKeyLabel = "Recovery key"
    /// Keep Your Messages Safe's leading footer button.
    package static let later = "Later"
    /// First-run overview read failed; the independent steps remain available.
    package static let firstRunSecurityReadFailed = "Couldn’t check this account’s security setup."
    /// The retried security overview is being read.
    package static let firstRunSecurityReading = "Checking this account’s security setup…"
    /// Get Notified's title.
    package static let notifyTitle = "Get notified"
    /// Get Notified's body.
    package static let notifyBody = "Fabric can notify you about new messages, even when it's closed."
    /// The background permission step's own heading.
    package static let loginItemsTitle = "Run in the background"
    /// The notification step's pending state.
    package static let awaitingNotificationPermission = "Waiting for your answer in macOS…"
    /// The notification request failed and can be retried from the same step.
    package static let notificationPermissionUnavailable = "Couldn’t finish asking macOS about notifications. Choose Turn On Notifications to ask again, or Not Now."
    /// Distinguishes the overview retry from the retry of the permission action.
    package static let firstRunRetrySecurity = "Retry Security Check"
    /// The user's permission decision shown on the next step.
    package static let notificationPermissionAllowed = "Notifications are on."
    /// The user's permission decision shown on the next step.
    package static let notificationPermissionDeclined = "Notifications are off."
    /// The Login Items step's body, explaining the system's prompt before it appears.
    package static let loginItemsBody =
        "To get new messages while it's closed, Fabric runs a background item. macOS asks you to allow it in Login Items."
    /// Get Notified's leading footer button.
    package static let notNow = "Not Now"
    /// Get Notified's primary.
    package static let turnOnNotifications = "Turn On Notifications"
    /// The primary action for the Login Items handoff within Get Notified.
    package static let allowBackgroundActivity = "Allow Background Activity"
    /// Done's title.
    package static let doneTitle = "You're signed in"
    /// Done's body, the Matrix ID emphasised.
    package static func doneBody(_ user: String) -> String {
        "\(user) is ready on this Mac."
    }
    /// Done's primary.
    package static let done = "Done"

    /// `text` as body runs, each occurrence of `emphasised` (a server name, an address, a Matrix ID) in Semibold
    /// `labelColor` (3.22.2).
    package static func runs(_ text: String, emphasising emphasised: String?) -> [SetupRun] {
        guard let emphasised, !emphasised.isEmpty, let range = text.range(of: emphasised) else {
            return [SetupRun(text)]
        }
        var runs: [SetupRun] = []
        let before = String(text[..<range.lowerBound])
        if !before.isEmpty {
            runs.append(SetupRun(before))
        }
        runs.append(SetupRun(emphasised, emphasised: true))
        runs += Self.runs(String(text[range.upperBound...]), emphasising: emphasised)
        return runs.filter { !$0.text.isEmpty }
    }
}
