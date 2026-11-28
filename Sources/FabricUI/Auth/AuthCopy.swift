package import FabricAPI
package import FabricAccount
internal import FabricCore
package import FabricPresentation
internal import FabricStrings

/// The sentences of the sign-in, registration, interactive-authentication and re-authentication sheets.
///
/// Every sentence is chosen by a typed value from a model's state, so a new failure case cannot be added to a model
/// without the compiler asking for its sentence here. The text is English and lives in this one place until
/// FabricStrings carries these keys (a package request of W11.4); no view writes a sentence of its own, and user
/// text (provider names) is only ever an argument.
///
/// ```swift
/// Text(AuthCopy.notice(.wrongCredentials))
/// ```
nonisolated package enum AuthCopy {
    /// Title of the server step.
    package static let serverTitle = "Sign in to Matrix"
    /// Label of the server field.
    package static let serverField = "Server or Matrix ID"
    /// The button that looks the server up.
    package static let continueButton = "Continue"
    /// The button that stops what runs.
    package static let cancelButton = "Cancel"
    /// The button of a browser step that opens its page in the default browser (DESIGN 3.22.12).
    package static let continueInBrowserButton = "Continue in Browser"
    /// The button of a browser step whose page is open: the user finished there.
    package static let doneButton = "Done"
    /// Progress text while the server is looked up.
    package static let discovering = "Looking up the server…"
    /// Progress text while a sign-in runs.
    package static let signingIn = "Signing in…"
    /// Progress text while the account is created locally.
    package static let creatingAccount = "Setting up your account…"
    /// Label of the user name field.
    package static let userField = "User name"
    /// Label of the password field.
    package static let passwordField = "Password"
    /// The password sign-in button.
    package static let signInButton = "Sign In"
    /// The OAuth button.
    package static let browserButton = "Continue in Browser"
    /// The OAuth account creation button.
    package static let createAccountButton = "Create Account"
    /// The device grant button.
    package static let anotherDeviceButton = "Sign In with Another Device"
    /// The back button of the methods screen.
    package static let chooseAnotherServer = "Use a Different Server"
    /// Warning about a plain http server on the local network.
    package static let insecureWarning = "This server is on your local network and does not use an encrypted connection."
    /// Title of the device grant step.
    package static let deviceGrantTitle = "Approve on Another Device"
    /// Instruction of the device grant step.
    package static let deviceGrantInstruction = "Open the address below on a device where you are signed in and enter this code."
    /// What a screen reader says about the device grant's QR image.
    package static let deviceGrantQRLabel = "QR code of the approval address"
    /// Progress text while the grant waits for approval.
    package static let deviceGrantWaiting = "Waiting for approval…"
    /// Label of the registration token field.
    package static let tokenField = "Registration token"
    /// Label of the email field.
    package static let emailField = "Email address"
    /// Label of the phone stage's country field.
    package static let countryField = "Country code"
    /// Label of the phone number field.
    package static let phoneField = "Phone number"
    /// Label of the text message's code field.
    package static let phoneCodeField = "Code"
    /// Button that sends the text message again.
    package static let resendCodeButton = "Resend Code"
    /// Title of the confirm-address step.
    package static let confirmTitle = "Check the Server Address"
    /// Title of the registration form.
    package static let registrationTitle = "Create an Account"
    /// Label of the confirmation field.
    package static let confirmationField = "Confirm password"
    /// The registration button.
    package static let registerButton = "Register"
    /// Progress text while the name is checked.
    package static let checkingName = "Checking the name…"
    /// Progress text while the registration runs.
    package static let registering = "Creating the account…"

    /// The button label of a single sign-on choice; the provider's name is user text and only an argument.
    package static func singleSignOnButton(_ choice: SingleSignOnChoice) -> String {
        switch choice {
        case .homeserverChoice: "Continue with Single Sign-On"
        case .provider(_, let name): "Continue with \(name.revealForDisplay())"
        }
    }

    /// What to tell the user about an unusable server entry or discovery result.
    package static func serverProblem(_ problem: ServerProblem) -> String {
        switch problem {
        case .entry(.empty): "Enter a server name, a Matrix ID or an address."
        case .entry(.invalidURL(.insecurePublicHost)): "Only servers on your local network may be used without encryption."
        case .entry(.invalidURL): "That is not a usable server address."
        case .entry(.invalidUserId): "That is not a valid Matrix ID."
        case .entry(.invalidServerName): "That is not a valid server name."
        case .discovery(let problem): discovery(problem)
        }
    }

    /// What discovery found wrong.
    package static func discovery(_ problem: DiscoveryProblem) -> String {
        switch problem {
        case .wellKnownInvalid: "The server published unusable settings. Check the address, or enter the server's address directly."
        case .wellKnownUnavailable: "The server couldn't share its settings right now. Check the address, or enter the server's address directly."
        case .baseURLInvalid: "The server published an address that is not valid."
        case .versionsUnreachable(let failure): "The server did not answer. \(connection(ConnectionNotice(failure)))"
        case .unsupportedVersions: "This server is too old for Fabric."
        case .signInMethodsUnreachable(let failure): "The server's sign-in methods could not be read. \(connection(ConnectionNotice(failure)))"
        case .noSignInMethods: "This server offers no way to sign in that Fabric supports."
        case .insecurePublicHost: "Only servers on your local network may be used without encryption."
        case .identityServerBaseURLMissing: "The server named an identity server without an address. Continue without one, or check the address."
        case .identityServerInvalid: "The server named an identity server with an address that is not valid."
        case .identityServerUnreachable(let failure):
            "The identity server the server named did not answer. \(connection(ConnectionNotice(failure)))"
        case .cancelled: "The lookup was cancelled."
        }
    }

    /// What to tell the user about a failed attempt.
    package static func notice(_ notice: SignInNotice) -> String {
        switch notice {
        case .wrongCredentials: "The user name or password is not right."
        case .wrongCredentialsForNumber(let hint):
            "The user name or password is not right. If \(hint.entry) is your user name, enter \(hint.matrixID) instead."
        case .phoneRegionNeeded: "Choose the country this phone number is dialled from."
        case .signInCodeRejected: "The code is not right, was used already or has expired. Generate a new one on your other device."
        case .accountDeactivated: "This account has been deactivated."
        case .accountRestricted(.locked): "This account is locked. Ask the server's administrator."
        case .accountRestricted(.suspended): "This account is suspended. Ask the server's administrator."
        case .weakPassword: "The server wants a stronger password. Choose a longer one, or one with more kinds of characters."
        case .methodNotOffered: "The server does not offer this way of signing in."
        case .browserUnavailable: "The sign-in window could not be opened."
        case .browserFailed(let code): "The sign-in window failed (code \(code))."
        case .callbackInvalid: "The browser returned something Fabric could not use. Try again."
        case .answerNotForThisSignIn: "The browser came back with an answer meant for another sign-in. Try again."
        case .declined: "You declined the sign-in."
        case .refusedByServer(let code): "The server refused this sign-in (\(code.wireValue)). Ask the server's administrator."
        case .authorizationServerTrouble: "The sign-in server is having trouble right now. Try again in a moment."
        case .browserSignInExpired: "That sign-in took too long. Sign in again."
        case .signInMayHaveFinished: L10n.signInMayHaveFinished()
        case .deviceMismatch: "The server created a different device than the one Fabric asked for."
        case .codeExpired: "The code expired before it was approved. Start again."
        case .accountCreationNotOffered: "This server does not let you create an account here."
        case .connection(let notice): connection(notice)
        case .accountNotCreated: "You are signed in, but Fabric could not set up the account on this Mac. Try again."
        case .registrationAbandoned(.unsupported): "Fabric cannot complete the steps this server asks for."
        case .registrationAbandoned(.invalidParameters(.terms)): termsUnusable
        case .registrationAbandoned(.browser): "The registration page could not be shown."
        case .registrationAbandoned(.failed(let failure)): connection(ConnectionNotice(failure))
        case .registrationAbandoned: "The registration did not finish."
        case .internalFault: "Something went wrong inside Fabric."
        }
    }

    /// What to tell the user about a failed request.
    package static func connection(_ notice: ConnectionNotice) -> String {
        switch notice {
        case .offline: "Fabric could not reach the server. Check your connection."
        case .noAnswer: "The server did not answer in time."
        case .rateLimited(.some(let delay)): "The server asks you to wait \(Self.seconds(delay)) seconds."
        case .rateLimited(.none): "The server asks you to wait a moment."
        case .serverUnavailable: "The server is having trouble. Try again later."
        case .unreadableAnswer: "The server answered with something Fabric cannot read."
        case .refused: "The server refused the request."
        case .sessionNeedsAttention: "Your session needs attention before this can be done."
        case .accountRestricted(let restriction): restricted(restriction)
        case .cancelled: "The request was cancelled."
        case .internalFault: "Something went wrong inside Fabric."
        case .authenticationUnavailable(let impasse): authenticationUnavailable(impasse)
        }
    }

    /// Why an account operation ended without asking: the server's check of who the user is cannot be finished here
    /// (`UIAImpasse`).
    package static func authenticationUnavailable(_ impasse: UIAImpasse) -> String {
        switch impasse {
        case .unsupported: "The server asks you to confirm it's you in a way Fabric can't complete here."
        case .invalidParameters(.terms): "The server sent terms Fabric can't show, so this can't continue. Try again later or contact the server's administrator."
        case .noProgress: "The server didn't accept Fabric's answer to its check, so this can't continue. Try again later."
        }
    }

    /// What to tell the user about a request refused because the server locked or suspended the account (CR-W12-72).
    package static func restricted(_ restriction: AccountRestriction?) -> String {
        switch restriction {
        case .some(.locked): "Your account is locked, so the server refused this. Ask your server's administrator."
        case .some(.suspended): "Your account is suspended, so the server refused this. Ask your server's administrator."
        case .none: "Your account is locked or suspended, so the server refused this. Ask your server's administrator."
        }
    }

    /// What to tell the user about the registration form.
    package static func registrationProblem(_ problem: RegistrationProblem) -> String {
        switch problem {
        case .nameEmpty: "Enter a user name."
        case .passwordEmpty: "Enter a password."
        case .passwordWeak(let shortfall): "The password needs \(Self.list(shortfall.unmet.map(Self.requirement)))."
        case .passwordsDiffer: "The two passwords differ."
        case .nameTaken: "That name is taken."
        case .nameInvalid: "That name is not allowed."
        case .connection(let notice): connection(notice)
        case .failed(let notice): Self.notice(notice)
        }
    }

    /// Title and instruction of one interactive stage, drawn in `form` (an account operation's sheet when not given).
    package static func stage(_ request: UIAStageRequest, form: SetupStageForm? = nil, flow: StageFlow? = nil) -> String {
        switch request.step {
        case .collectPassword(.user(let account)):
            passwordFor(account, flow: flow)
        case .collectPassword:
            "Enter your password to continue."
        case .acceptTerms: "Read and accept the terms to continue."
        case .collectRegistrationToken: "Enter the registration token the server's administrator gave you."
        case .collectEmailAddress: "Enter the email address to verify."
        case .awaitEmailValidation: "Follow the link in the email, then continue."
        case .collectPhoneNumber: "Enter the phone number to verify."
        case .awaitPhoneValidation(let pending):
            switch pending.code {
            case .submitURL: "Enter the code in the text message sent to \(pending.number.number)."
            case .serverValidates: "Follow the text message sent to \(pending.number.number), then continue."
            }
        case .completeInBrowser(_, let stage):
            switch request.browser {
            case .toOpen, .unconfirmed: browserStep(stage, form: form)
            case .opened: "Finish in your browser, then click Done."
            }
        case .submitDummy, .submitTerms, .unsupported: "Continue in the browser."
        case .invalidParameters(.terms): "The server sent terms Fabric can't show, so this can't continue. Try again later or contact the server's administrator."
        }
    }

    /// A password stage's sentence for `account`: whose password and what the operation that asked is for (C-174), so a
    /// deactivation and a routine device change never read alike once the question that led there is hidden; during
    /// registration, or for a flow nothing names, the plain sentence.
    static func passwordFor(_ account: String, flow: StageFlow?) -> String {
        switch flow {
        case .securityAction?: "Enter the password for \(account) to change how its messages are kept safe."
        case .signOutDevices?: "Enter the password for \(account) to sign out the devices you chose."
        case .signInCode?: "Enter the password for \(account) to get a sign-in code for another device."
        case .changePassword?: "Enter the current password for \(account) to change it."
        case .signOutEverywhere?: "Enter the password for \(account) to sign it out of every device."
        case .deactivateAccount?: "Enter the password for \(account) to deactivate it."
        case .contacts?: "Enter the password for \(account) to change its email addresses and phone numbers."
        case .guestUpgrade?: "Enter the password you chose for \(account) to finish creating the account."
        case .registration?, nil: "Enter your password to continue."
        }
    }

    /// What a browser step's page is for, before it opens (DESIGN 3.22.12, one sentence per stage type): confirming it is
    /// you with the server's single sign-on when an account operation asks again (the owner's Google account on his
    /// company's server has no password, so this is how he confirms removing a device, deactivating or resetting his
    /// identity), the check that a person is there, the reset on the server's account page, and any other step,
    /// single sign-on during registration included, completed for the server.
    package static func browserStep(_ stage: BrowserStage, form: SetupStageForm?) -> String {
        let server = form?.server?.name
        let registering = if case .registration = form { true } else { false }
        switch stage {
        case .accountManagement:
            return "To reset your identity, confirm the reset on \(server.map { "\($0)'s" } ?? "your server's") account page."
        case .fallback(.sso) where !registering:
            return "Confirm it's you in your browser."
        case .fallback(.recaptcha):
            return "Complete the check in your browser."
        case .fallback:
            return "Complete this step for \(server ?? "your server") in your browser."
        }
    }

    /// Why registration stopped on terms the server sent but Fabric cannot show (a policy without a version, a
    /// translation or a usable address): the spec says registration stops with an error presented to the user.
    package static let termsUnusable =
        "The server sent terms Fabric can't show, so registration stopped. Try again later or contact the server's administrator."

    /// What to tell the user about a phone number that cannot be sent.
    package static func phoneNumberProblem(_ problem: PhoneNumberError) -> String {
        switch problem {
        case .countryNotTwoLetters: "Enter the two-letter country code, such as GB or US."
        case .numberEmpty: "Enter a phone number."
        }
    }

    /// What to tell the user about a validation code that cannot be sent.
    package static func validationCodeProblem(_ problem: ValidationCodeError) -> String {
        switch problem {
        case .empty: "Enter the code."
        case .tooLong: "That code is too long. Enter the code from the message."
        }
    }

    /// Why the previous attempt of a stage was refused, or nothing when it was not: a browser step the user clicked
    /// Done in while the server still lists it says the server has not confirmed yet, a phone number the server
    /// refused (`M_THREEPID_IN_USE`, `M_THREEPID_DENIED`) says why, so the user enters another (DESIGN 3.22.12), and
    /// the code's typed outcomes (`UIAExchange.phoneCodeChecked(_:)`) name a wrong code, too many attempts and an
    /// ended validation, after which the number is asked for again.
    package static func stageRejection(_ request: UIAStageRequest) -> String? {
        if case .unconfirmed = request.browser {
            return "The server hasn't confirmed yet."
        }
        switch (request.step, request.previousAttempt) {
        case (_, .none): return nil
        case (.collectPhoneNumber, .rejected(.threepidInUse)): return "This phone number is already used by another account."
        case (.collectPhoneNumber, .rejected(.threepidDenied)): return "The server doesn't accept this phone number."
        case (.collectPhoneNumber, .rejected(.threepidAuthFailed)): return "The code expired. Enter the number again to get a new one."
        case (.awaitPhoneValidation, .rejected(.threepidAuthFailed)): return "That isn't the code in the text message. Try again."
        case (.awaitPhoneValidation, .rejected(.limitExceeded)): return "Too many tries. Wait a moment, then try again."
        case (_, .rejected): return "The server did not accept that. Try again."
        }
    }

    /// What to tell the user about a re-authentication that did not resume the session.
    package static func reauthNotice(_ notice: ReauthNotice) -> String {
        switch notice {
        case .signIn(let notice): Self.notice(notice)
        case .differentUser: "That was a different account. Sign in as the account you were using."
        case .continuityUnchecked(let notice): "Fabric could not check that this is still your device. \(connection(notice))"
        case .storeFailed: "The new session could not be saved on this Mac."
        case .registryFailed: "The account's state could not be saved on this Mac."
        case .stageChanged: "The account changed meanwhile. Close this window and look again."
        }
    }

    /// Title of the re-authentication sheet, in sentence case as Slack's page titles are.
    package static let reauthTitle = "Sign in again"
    /// Explanation on the re-authentication sheet.
    package static let reauthExplanation = "The server ended this session. Your messages and keys stay on this Mac; sign in again as the same user."
    /// Reassures the person whose account is being reauthenticated and names its full Matrix ID.
    package static func reauthExplanation(for account: String) -> String {
        "The server ended this session. Your messages and keys stay on this Mac. Sign in again as \(account)."
    }

    /// Result when the session resumed.
    package static let reauthResumed = "You are signed in again."
    /// Result when the device was replaced.
    package static let reauthReplaced = "The server no longer knows this device. Your old messages stay readable; sign in with a new device."
    /// Names the account whose retired device the sign-in has just explained.
    package static func reauthReplaced(for account: String) -> String {
        "The server no longer knows this device for \(account). Your old messages stay readable. Sign in with a new device."
    }
    /// Result when nothing is needed.
    package static let reauthNotNeeded = "This account does not need to sign in again."

    /// What a password still needs to meet one requirement of the strength rule.
    package static func requirement(_ requirement: PasswordRequirement) -> String {
        switch requirement {
        case .minimumLength: "at least \(PasswordStrength.minimumLength) characters"
        case .lowercaseLetter: "a lowercase letter"
        case .uppercaseLetter: "an uppercase letter"
        case .digit: "a number"
        case .symbol: "a symbol"
        }
    }

    /// English list of `items`: "a", "a and b", "a, b and c".
    private static func list(_ items: [String]) -> String {
        guard let last = items.last, items.count > 1 else {
            return items.first ?? ""
        }
        return "\(items.dropLast().joined(separator: ", ")) and \(last)"
    }

    /// Whole seconds of a delay, rounded up.
    private static func seconds(_ delay: Duration) -> Int {
        let parts = delay.components
        let whole = min(parts.seconds, Int64.max - 1)
        return Int(clamping: parts.attoseconds > 0 ? whole + 1 : whole)
    }
}
