package import FabricAPI
package import FabricAccount
package import FabricCore

/// Where the sign-in sheet stands (ES 1.4.3). Every state either waits for the user or has a task that ends in
/// another state, and every failure lands in a state with a notice, so the sheet never hangs on a spinner.
nonisolated package enum SignInState: Sendable, Equatable {
    /// The server field is shown, with why the last entry was not usable.
    case askingServer(ServerProblem?)
    /// Discovery runs.
    case discovering
    /// Discovery data was unusable; the user confirms or corrects the address.
    case confirmingServer(DiscoveryProblem)
    /// The methods are shown, with the failure of the last attempt.
    case choosing(SignInOptions, SignInNotice?)
    /// A sign-in attempt runs.
    case working(SignInOptions, SignInWork)
    /// A device grant waits for the user to approve it on another device.
    case showingDeviceGrant(SignInOptions, DeviceGrantPrompt)
    /// The user chose to create an account on a legacy server: the host shows the registration form
    /// (`RegistrationModel`) for this homeserver, and returns here when the user goes back.
    case registrationRequested(SignInOptions)
    /// The account exists.
    case signedIn(AccountKey)
}

/// Why the server field is shown again.
nonisolated package enum ServerProblem: Sendable, Equatable {
    /// The text is not a user ID, server name or URL.
    case entry(ServerEntryError)
    /// Discovery found the server unusable.
    case discovery(DiscoveryProblem)
}

/// What a running sign-in attempt does.
nonisolated package enum SignInWork: Sendable, Equatable {
    /// A password sign-in.
    case password
    /// A single sign-on session in the browser.
    case singleSignOn
    /// A sign-in with a code generated on another signed-in device (`m.login.token`).
    case signInCode
    /// An OAuth authorisation, signing in or creating an account.
    case oauth(AuthorizationIntent)
    /// Waiting for the device grant to be approved.
    case deviceGrant
    /// The browser of a single sign-on or OAuth sign-in handed back and its last requests run, or one of them failed for
    /// a reason that can pass and goes again.
    case finishing(SignInFinishStep)
    /// A guest registration (`POST /register?kind=guest`, EI 1.36).
    case guest
    /// The server accepted; the account and its store are being created.
    case creatingAccount
}

/// Why the last attempt did not sign the user in, reduced to what the user can act on. A cancelled attempt has no
/// notice: the user did it.
nonisolated package enum SignInNotice: Sendable, Equatable {
    /// The server rejected the user name or password.
    case wrongCredentials
    /// The server rejected the password of an entry made of digits alone, which was sent as a phone number
    /// (`m.id.phone`): the wrong-password sentence, then the hint that a user name of digits is typed as a full Matrix
    /// ID (DESIGN 3.22.5).
    case wrongCredentialsForNumber(UserNameHint)
    /// The name field reads as a phone number but no region is chosen in the pop-up, so its country is unknown;
    /// nothing was sent.
    case phoneRegionNeeded
    /// The server refused the sign-in code: mistyped, used already or expired (`M_FORBIDDEN` on `m.login.token`).
    case signInCodeRejected
    /// The account was deactivated.
    case accountDeactivated
    /// The account is locked or suspended; signing in again cannot clear it.
    case accountRestricted(AccountRestriction)
    /// The server refused the new password as too weak (`M_WEAK_PASSWORD`); another password may pass.
    case weakPassword
    /// The server does not offer this method.
    case methodNotOffered
    /// No window could present the browser sheet, or another sheet is open.
    case browserUnavailable
    /// The system browser session failed with this code.
    case browserFailed(code: Int)
    /// The browser returned to Fabric with something Fabric does not understand.
    case callbackInvalid
    /// The server or the user refused the authorisation.
    case denied
    /// The server created another device than the one requested.
    case deviceMismatch
    /// The device code expired before it was approved.
    case codeExpired
    /// The server does not support creating an account this way.
    case accountCreationNotOffered
    /// A request failed.
    case connection(ConnectionNotice)
    /// The server accepted, but Fabric could not create the account locally.
    case accountNotCreated(AccountCreationFailure)
    /// Registration was abandoned for this reason.
    case registrationAbandoned(UIAAbandonment)
    /// A fault inside Fabric.
    case internalFault

    /// The notice a legacy sign-in failure stands for, none for a cancellation.
    package init?(_ failure: SignInFailure) {
        switch failure {
        case .wrongCredentials: self = .wrongCredentials
        case .userDeactivated: self = .accountDeactivated
        case .accountRestricted(let restriction): self = .accountRestricted(restriction)
        case .weakPassword: self = .weakPassword
        case .methodNotOffered: self = .methodNotOffered
        case .browser(let failure): self.init(failure)
        case .cancelled, .interactiveAuthentication(.cancelledByUser): return nil
        case .callbackInvalid: self = .callbackInvalid
        case .interactiveAuthentication(let reason): self = .registrationAbandoned(reason)
        case .network(let failure): self = .connection(ConnectionNotice(failure))
        }
    }

    /// The notice an OAuth failure stands for, none for a cancellation.
    package init?(_ failure: OAuthFailure) {
        switch failure {
        case .registrationNotOffered, .deviceGrantNotOffered: self = .methodNotOffered
        case .registration(let failure), .exchange(let failure), .identity(let failure), .deviceAuthorization(let failure):
            self = .connection(ConnectionNotice(failure))
        case .attempt(.signUpNotOffered): self = .accountCreationNotOffered
        case .attempt(.unbuildableURL), .unbuildableDeviceId: self = .internalFault
        case .browser(let failure): self.init(failure)
        case .cancelled: return nil
        case .denied: self = .denied
        case .malformedCallback: self = .callbackInvalid
        case .deviceMismatch: self = .deviceMismatch
        case .deviceGrantExpired: self = .codeExpired
        }
    }

    /// The notice a browser failure stands for, none when the user closed the sheet.
    package init?(_ failure: WebAuthFailure) {
        switch failure {
        case .cancelledByUser: return nil
        case .alreadyInProgress, .presentationUnavailable: self = .browserUnavailable
        case .systemFailure(let code): self = .browserFailed(code: code)
        }
    }
}
