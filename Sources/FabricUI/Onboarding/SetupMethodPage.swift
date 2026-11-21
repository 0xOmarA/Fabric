internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation

/// Step 2, the method page (DESIGN 3.22.5), worked out from `SignInOptions` alone: every method, link and button comes
/// from what the server supports, and one that it does not support is not drawn. Top to bottom, as Slack's "Sign in to
/// Slack" puts its provider buttons over its email form (`states/001`, `preferences/072`): the browser buttons and Sign
/// In with Another Device…, the "or" divider only between those buttons and the password fields, the account and
/// password fields with Forgot password? under them, Create Account… with its lead-in, and the uncommon ways in. The
/// notice slot sits under the buttons when its notice is about one of them, under the password fields otherwise.
nonisolated struct MethodPage {
    /// The server's methods.
    let options: SignInOptions
    /// The server the page names.
    let server: SetupServer
    /// The failure of the last attempt.
    let notice: SignInNotice?
    /// The attempt that runs, if one does.
    let work: SignInWork?
    /// The window's context.
    let context: SetupContext

    /// Whether a request the page sent is running.
    private var isBusy: Bool {
        work != nil
    }

    /// The page.
    var page: SetupPage {
        var parts: [SetupPart] = Self.browserMethods(of: options, server: server).map(SetupPart.method)
        if options.oauth?.signsInWithAnotherDevice == true {
            parts.append(.method(SetupMethod(SetupCopy.anotherDevice, image: .symbol(.qrcode), action: .signInWithAnotherDevice)))
        }
        let hasButtons = !parts.isEmpty
        let notice = methodNotice.map(SetupPart.notice)
        if let notice, noticeConcernsButtons {
            parts.append(notice)
        }
        if options.password, hasButtons {
            parts.append(.divider)
        }
        parts += passwordParts
        if let notice, !noticeConcernsButtons {
            parts.append(notice)
        }
        parts += createAccountParts
        parts += otherOptionParts
        let continues = options.password ? SetupFooterButton(SetupCopy.continueButton, action: .signInWithPassword, isEnabled: canSignIn) : nil
        return SetupPage(
            header: .serverTile(server), title: SetupCopy.signInTo(server.name), body: body, parts: parts,
            footer: SetupPages.footer(busy: isBusy, primary: continues, primaryRuns: work == .password), isBusy: isBusy,
            refusalShakes: shownPasswordRefusal != nil)
    }

    /// Whether the notice under the methods is about a method button (a browser method or the device grant that runs or
    /// failed), so it sits under the buttons; a page without the password method has only buttons.
    private var noticeConcernsButtons: Bool {
        guard options.password else {
            return true
        }
        switch work {
        case .singleSignOn?, .oauth?, .deviceGrant?, .finishing?:
            return true
        case .password?, .signInCode?, .guest?, .creatingAccount?:
            return false
        case nil:
            switch context.retry {
            case .continueWithOAuth?, .singleSignOn?, .signInWithAnotherDevice?: return true
            default: return false
            }
        }
    }

    /// The body: the Matrix ID step 1 gave, the insecure-connection line, or none.
    private var body: SetupBody? {
        if options.warnsAboutInsecureConnection {
            return .insecureWarning(AuthCopy.insecureWarning)
        }
        return context.enteredUser.map { .text([SetupRun($0, emphasised: true)]) }
    }

    /// Whether Continue can be pressed: whenever nothing runs, as Slack's sign-in button stays pressable over empty
    /// fields; Continue over an empty field asks for it (`SetupContext.unfilled`).
    private var canSignIn: Bool {
        !isBusy
    }

    /// The account field (when step 1 gave a server address), the region pop-up while it reads as a number, the
    /// password field, its refusal, and Forgot Password? with its probe line or the reset contact line.
    private var passwordParts: [SetupPart] {
        guard options.password else {
            return []
        }
        var parts: [SetupPart] = []
        if context.enteredUser == nil {
            parts.append(.field(SetupField(.account, placeholder: SetupCopy.accountPlaceholder)))
            if context.unfilled == .account, !isBusy {
                parts.append(.notice(.refusal(SetupCopy.enterAccount)))
            }
            if context.accountReadsAsNumber {
                parts.append(.regionPopUp(context.region))
            }
        }
        parts.append(.field(SetupField(.password, placeholder: SetupCopy.passwordPlaceholder, kind: .secure)))
        if work == .password {
            parts.append(.notice(.status(AuthCopy.signingIn)))
        } else if context.unfilled == .password {
            parts.append(.notice(.refusal(SetupCopy.enterPassword)))
        } else if let refusal = shownPasswordRefusal {
            parts.append(.notice(.refusal(refusal)))
        }
        let resetOffer = context.withdrawnResetServer == server.name ? .notOffered : options.passwordReset
        switch resetOffer {
        case .offered:
            parts.append(.trailingLink(SetupLink(SetupCopy.forgotPassword, action: .forgotPassword, isEnabled: !isBusy)))
        case .notOffered:
            if shownPasswordRefusal != nil {
                parts.append(.line(SetupLine(SetupCopy.resetContact(server.name), alignment: .trailing)))
            }
        }
        return parts
    }

    /// The wrong-password sentence the page draws under the password: none while Continue's newer answer, a field it
    /// found empty, is drawn instead, so pressing Continue over a cleared password always says what it wants.
    private var shownPasswordRefusal: String? {
        context.unfilled == nil ? passwordRefusal : nil
    }

    /// The wrong-password sentence of 3.22.13, with the numeric-name hint after a refused number; none on a page without
    /// the password field, which has no field to put it under, so the notice is said as a weather line instead.
    private var passwordRefusal: String? {
        guard options.password else {
            return nil
        }
        let wrong = context.enteredUser == nil ? SetupCopy.wrongAccountOrPassword : SetupCopy.wrongPassword
        switch notice {
        case .wrongCredentials?: return wrong
        case .wrongCredentialsForNumber(let hint)?: return "\(wrong) \(SetupCopy.numericNameHint(hint))"
        default: return nil
        }
    }

    /// The browser buttons of `options`: the prominent one an `oauth_aware_preferred` server offers alone, or "Continue
    /// with example.org" for OAuth and the server's own single sign-on page, then each identity provider with its
    /// picture. The re-authentication page offers the same.
    static func browserMethods(of options: SignInOptions, server: SetupServer) -> [SetupMethod] {
        if options.prefersOAuth {
            let method =
                options.oauth != nil
                ? SetupMethod(SetupCopy.continueWith(server.name), image: .serverTile(server), style: .prominent, action: .continueWithOAuth)
                : SetupMethod(SetupCopy.continueInBrowser, style: .prominent, action: .singleSignOn(.homeserverChoice))
            return [method]
        }
        var methods: [SetupMethod] = []
        if options.oauth != nil {
            methods.append(SetupMethod(SetupCopy.continueWith(server.name), image: .serverTile(server), action: .continueWithOAuth))
        }
        for choice in options.singleSignOn {
            switch choice {
            case .homeserverChoice:
                if options.oauth == nil {
                    methods.append(SetupMethod(SetupCopy.continueWith(server.name), image: .serverTile(server), action: .singleSignOn(choice)))
                }
            case .provider(_, let name):
                let image: SetupMethodImage = options.picture(of: choice).image.map(SetupMethodImage.picture) ?? .none
                methods.append(SetupMethod(name.revealForDisplay(), image: image, action: .singleSignOn(choice)))
            }
        }
        return methods
    }

    /// The notice under the methods: the status while a browser method or the device grant runs, or the weather line
    /// of any failure that is not the wrong password.
    private var methodNotice: SetupNotice? {
        switch work {
        case .singleSignOn?, .oauth?:
            return .status(SetupCopy.continueInTheBrowser)
        case .finishing(.finishing)?:
            return .status(SetupCopy.finishingSignIn)
        case .finishing(.retrying)?:
            return .status(SetupCopy.finishingAgain(server.name))
        case .deviceGrant?:
            return .status(SetupCopy.waiting)
        case .password?, .signInCode?, .guest?, .creatingAccount?:
            return nil
        case nil:
            guard let notice, passwordRefusal == nil else {
                return nil
            }
            return SetupPages.weather(notice, context: context)
        }
    }

    /// Create Account… with its lead-in (item 4), by the route the server's options give, and its probe line.
    private var createAccountParts: [SetupPart] {
        let leadIn = SetupCopy.newTo(server.name)
        var parts: [SetupPart] = []
        switch options.accountCreation {
        case .oauth?, .singleSignOn?:
            parts.append(.createAccount(SetupLink(SetupCopy.createAccount, action: .createAccount, isEnabled: !isBusy, hint: leadIn), leadIn: leadIn))
        case .legacyRegistration?:
            switch options.registration {
            case .offered:
                parts.append(.createAccount(SetupLink(SetupCopy.createAccount, action: .createAccount, isEnabled: !isBusy, hint: leadIn), leadIn: leadIn))
            case .checking, .didNotAnswer:
                let link = SetupLink(SetupCopy.createAccount, action: .createAccount, isEnabled: false, hint: probeHint(options.registrationProbeLine))
                parts.append(.createAccount(link, leadIn: leadIn))
            case .notOffered:
                break
            }
        case nil:
            break
        }
        if let line = options.registrationProbeLine {
            parts.append(.line(probeLine(line, alignment: .centre)))
        }
        return parts
    }

    /// The uncommon ways in (item 5): a pull-down when both are offered, one link when one is, nothing otherwise.
    private var otherOptionParts: [SetupPart] {
        var links: [SetupLink] = []
        if options.acceptsSignInCode, !options.prefersOAuth {
            links.append(SetupLink(SetupCopy.useSignInCode, action: .openSignInCode, isEnabled: !isBusy))
        }
        if options.guest, !options.prefersOAuth {
            links.append(SetupLink(SetupCopy.continueAsGuest, action: .openGuest, isEnabled: !isBusy))
        }
        switch links.count {
        case 0: return []
        case 1: return [.otherOption(links[0])]
        default: return [.otherOptions(links)]
        }
    }

    /// The VoiceOver hint of a link a probe gates: its status line's sentence.
    private func probeHint(_ line: ProbeLine?) -> String? {
        line.map { probeLine($0, alignment: .centre).text }
    }

    /// A probe's status line: "Checking with example.org…", or the weather sentence once it gave up.
    private func probeLine(_ line: ProbeLine, alignment: SetupAlignment) -> SetupLine {
        switch line {
        case .checking: SetupLine(SetupCopy.checking(server.name), alignment: alignment)
        case .didNotAnswer: SetupLine(SetupCopy.didNotAnswer(server.name), alignment: alignment)
        }
    }
}
