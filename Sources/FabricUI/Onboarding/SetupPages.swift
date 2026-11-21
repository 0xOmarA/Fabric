internal import FabricAPI
internal import FabricAccount
package import FabricPresentation
internal import Foundation

/// Which page of the method page's family the window shows while the sign-in model offers the server's methods: the
/// methods themselves, or one of the uncommon ways in that each has a page of its own (DESIGN 3.22.7, 3.22.11).
nonisolated package enum SetupRoute: Sendable, Equatable {
    /// The method page.
    case methods
    /// Use a Sign-In Code…'s page.
    case signInCode
    /// Continue as Guest…'s page.
    case guest
    /// Forgot Password?'s pages.
    case reset
}

/// What the setup window knows besides the sign-in model's state: what step 1 was given, what the fields hold, how the
/// window was opened and which page of the method page's family it shows.
nonisolated package struct SetupContext: Sendable, Equatable {
    /// The server's name as the pages write it ("example.org"); none before step 1's Continue.
    package var serverName: String?
    /// The Matrix ID step 1 gave, when it gave one: the method page names it in its body and has no account field.
    package var enteredUser: String?
    /// The fields' text.
    package var values: [SetupFieldID: String]
    /// Whether Add Account… opened the window, so step 1's leading button reads Cancel (3.22.1).
    package var openedByAddAccount: Bool
    /// The region the pop-up shows while the account field reads as a phone number.
    package var region: PhoneRegion?
    /// The page of the method page's family shown.
    package var route: SetupRoute
    /// The server that withdrew its reset flow while the new-password request was underway.
    package var withdrawnResetServer: String?
    /// Whether the reset signs the account's other devices out (3.22.8: on by default).
    package var signsOutOtherDevices = true
    /// The attempt Try Again repeats: the last method the window started. None when the attempt that failed started
    /// elsewhere, and then no Try Again is drawn.
    package var retry: SetupAction?
    /// The field Continue found empty, which the page asks to be filled until it is typed into.
    package var unfilled: SetupFieldID?

    /// A context with nothing typed.
    package init(
        serverName: String? = nil, enteredUser: String? = nil, values: [SetupFieldID: String] = [:], openedByAddAccount: Bool = false,
        region: PhoneRegion? = nil, route: SetupRoute = .methods
    ) {
        self.serverName = serverName
        self.enteredUser = enteredUser
        self.values = values
        self.openedByAddAccount = openedByAddAccount
        self.region = region
        self.route = route
    }

    /// Whether `field` holds text other than spaces.
    package func holdsText(_ field: SetupFieldID) -> Bool {
        !(values[field] ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Whether the account field's text reads as a phone number, which shows the region pop-up under it (3.22.5).
    package var accountReadsAsNumber: Bool {
        guard let text = values[.account], holdsText(.account) else {
            return false
        }
        return SignInIdentifier.readsAsNumber(text)
    }
}

/// The pages of the setup window (DESIGN 3.22, 3.23), each a `SetupPage` worked out from the sign-in model's state and
/// the window's context, so every state is a value the tests enumerate and the view draws exactly.
///
/// ```swift
/// let page = SetupPages.page(for: model.state, context: context)
/// ```
nonisolated package enum SetupPages {
    /// The page of `state`.
    package static func page(for state: SignInState, context: SetupContext) -> SetupPage {
        switch state {
        case .askingServer(let problem):
            return serverPage(context: context, notice: problem.map { serverNotice($0, context: context) })
        case .discovering:
            return serverPage(context: context, notice: .status(SetupCopy.lookingUp(context.serverName ?? context.values[.server] ?? "")), busy: true)
        case .confirmingServer(let problem):
            return serverPage(context: context, notice: callout(problem, context: context))
        case .choosing(let options, let notice):
            return choosingPage(options, notice: notice, busy: nil, context: context)
        case .working(_, .creatingAccount), .signedIn:
            return settingUpPage(context: context)
        case .working(let options, let work):
            return choosingPage(options, notice: nil, busy: work, context: context)
        case .showingDeviceGrant(let options, let prompt):
            return deviceGrantPage(options, prompt: prompt, context: context)
        case .registrationRequested(let options):
            return createAccountPage(server: server(of: options, context: context), problem: nil, busy: false, context: context)
        }
    }

    /// The server a page names: the name step 1 gave, or the homeserver's host.
    static func server(of options: SignInOptions, context: SetupContext) -> SetupServer {
        SetupServer(name: context.serverName ?? options.homeserver.url.host() ?? options.homeserver.url.absoluteString)
    }

    // MARK: Step 1

    /// Step 1 (3.22.4): the app icon, the server field and Continue, which, as Slack's sign-in button, stays pressable
    /// over an empty field (an empty entry gets its notice); busy while discovery runs.
    static func serverPage(context: SetupContext, notice: SetupNotice?, busy: Bool = false) -> SetupPage {
        var parts: [SetupPart] = [.field(SetupField(.server, placeholder: SetupCopy.serverPlaceholder))]
        if let notice {
            parts.append(.notice(notice))
        }
        let leading: SetupFooterButton? =
            busy
            ? SetupFooterButton(SetupCopy.cancelButton, action: .cancel)
            : context.openedByAddAccount ? SetupFooterButton(SetupCopy.cancelButton, action: .cancel) : nil
        let continues = SetupFooterButton(SetupCopy.continueButton, action: .submitServer, isEnabled: !busy)
        let primary = busy ? continues.running() : continues
        return SetupPage(
            header: .appIcon, title: SetupCopy.signInTitle, body: .plain(SetupCopy.serverBody), parts: parts,
            footer: SetupFooter(leading: leading, trailing: primary), isBusy: busy)
    }

    /// Step 1's notice for an unusable entry or a failed lookup (3.22.13): weather lines, since Fabric cannot tell a
    /// typo from a server that is down.
    static func serverNotice(_ problem: ServerProblem, context: SetupContext) -> SetupNotice {
        let server = context.serverName ?? context.values[.server] ?? ""
        switch problem {
        case .entry, .discovery(.unsupportedVersions):
            return .weather(AuthCopy.serverProblem(problem), [])
        case .discovery(.identityServerInvalid), .discovery(.identityServerUnreachable):
            return .callout(SetupCopy.identityServerUnusable(server), [SetupLink(SetupCopy.change, action: .changeServer)])
        case .discovery(.versionsUnreachable(.connectivity)), .discovery(.signInMethodsUnreachable(.connectivity)):
            return .weather(SetupCopy.offline, [])
        case .discovery:
            return .weather(SetupCopy.noServer(server), [])
        }
    }

    /// The `confirmingServer` callout (3.22.4, 3.22.13): Use Anyway and Change, or Change alone where the spec stops
    /// the sign-in; an insecure local server adds its warning.
    static func callout(_ problem: DiscoveryProblem, context: SetupContext) -> SetupNotice {
        let server = context.serverName ?? context.values[.server] ?? ""
        let change = SetupLink(SetupCopy.change, action: .changeServer)
        let anyway = SetupLink(SetupCopy.useAnyway, action: .useServerAnyway)
        switch problem {
        case .identityServerInvalid, .identityServerUnreachable:
            return .callout(SetupCopy.identityServerUnusable(server), [change])
        case .wellKnownInvalid, .wellKnownUnavailable, .identityServerBaseURLMissing:
            return .callout(SetupCopy.settingsUnavailable(server), [anyway, change])
        case .insecurePublicHost:
            return .callout(AuthCopy.insecureWarning, [anyway, change])
        default:
            return .callout(AuthCopy.discovery(problem), [anyway, change])
        }
    }

    // MARK: Step 2 and its family

    /// The page while the server's methods are offered or one of them runs.
    static func choosingPage(_ options: SignInOptions, notice: SignInNotice?, busy work: SignInWork?, context: SetupContext) -> SetupPage {
        let server = server(of: options, context: context)
        switch (context.route, work) {
        case (.signInCode, _), (_, .signInCode?):
            return signInCodePage(server: server, notice: notice, busy: work != nil, context: context)
        case (.guest, _), (_, .guest?):
            return guestPage(server: server, notice: notice, busy: work != nil, context: context)
        case (.methods, _), (.reset, _):
            return MethodPage(options: options, server: server, notice: notice, work: work, context: context).page
        }
    }

    /// Use a Sign-In Code…'s page (3.22.7). Continue stays pressable over the empty field, as Slack's sign-in button
    /// does; pressed there it asks for the code (`SetupContext.unfilled`).
    static func signInCodePage(server: SetupServer, notice: SignInNotice?, busy: Bool, context: SetupContext) -> SetupPage {
        var parts: [SetupPart] = [.field(SetupField(.signInCode, placeholder: SetupCopy.signInCodeTitle, kind: .code))]
        if busy {
            parts.append(.notice(.status(AuthCopy.signingIn)))
        } else if context.unfilled == .signInCode {
            parts.append(.notice(.refusal(SetupCopy.enterSignInCode)))
        } else if notice == .signInCodeRejected {
            parts.append(.notice(.refusal(SetupCopy.signInCodeRefused)))
        } else if let notice {
            parts.append(.notice(weather(notice, context: context)))
        }
        return SetupPage(
            header: .serverTile(server), title: SetupCopy.signInCodeTitle,
            body: .text(SetupCopy.runs(SetupCopy.signInCodeBody(server.name), emphasising: server.name)), parts: parts,
            footer: footer(busy: busy, primary: SetupFooterButton(SetupCopy.continueButton, action: .submitSignInCode, isEnabled: !busy)),
            isBusy: busy, reservedStatusLine: SetupCopy.signInCodeRefused)
    }

    /// Continue as Guest…'s page (3.22.11).
    static func guestPage(server: SetupServer, notice: SignInNotice?, busy: Bool, context: SetupContext) -> SetupPage {
        var parts: [SetupPart] = [.field(SetupField(.guestName, placeholder: SetupCopy.guestNamePlaceholder))]
        if busy {
            parts.append(.notice(.status(AuthCopy.signingIn)))
        } else if notice == .methodNotOffered {
            parts.append(.notice(.weather(SetupCopy.guestsRefused(server.name), [])))
        } else if let notice {
            parts.append(.notice(weather(notice, context: context)))
        }
        return SetupPage(
            header: .serverTile(server), title: SetupCopy.guestTitle, body: .plain(SetupCopy.guestBody), parts: parts,
            footer: footer(busy: busy, primary: SetupFooterButton(SetupCopy.continueButton, action: .continueAsGuest, isEnabled: !busy)), isBusy: busy)
    }

    /// The device grant's page (3.22.9): the QR code, the code, the address where the code is typed (RFC 8628 3.3: the
    /// `verification_uri` beside the code, for a device without a camera and for VoiceOver, whose label of the picture
    /// names the address too) and "Waiting…".
    static func deviceGrantPage(_ options: SignInOptions, prompt: DeviceGrantPrompt, context: SetupContext) -> SetupPage {
        SetupPage(
            header: .serverTile(server(of: options, context: context)), title: SetupCopy.deviceGrantTitle, body: .plain(SetupCopy.deviceGrantBody),
            parts: [
                .qrCode(prompt.verificationURIComplete ?? prompt.verificationURI, address: prompt.verificationURI), .grantCode(prompt.userCode),
                .line(SetupLine(SetupCopy.deviceGrantAddress(prompt.verificationURI), alignment: .centre)), .notice(.status(SetupCopy.waiting)),
            ],
            footer: SetupFooter(leading: SetupFooterButton(SetupCopy.cancelButton, action: .cancel)))
    }

    /// "Setting up your account…" (3.22.9): the server's tile, the title and a spinner, with an empty footer.
    static func settingUpPage(context: SetupContext) -> SetupPage {
        let header: SetupHeader = context.serverName.map { .serverTile(SetupServer(name: $0)) } ?? .appIcon
        return SetupPage(header: header, title: SetupCopy.settingUp, parts: [.spinner], footer: .empty, isBusy: true)
    }

    /// The Create Account page (3.22.6): the user name with the server straight after it, the new password pair and its
    /// help line, or the refusal of what was typed under the field it concerns. Continue stays pressable over empty
    /// fields, as Slack's sign-up button does (`states/003`); the registration form refuses an empty user name or
    /// password under its field.
    package static func createAccountPage(server: SetupServer, problem: RegistrationProblem?, busy: Bool, context: SetupContext) -> SetupPage {
        var parts: [SetupPart] = [.field(SetupField(.userName, placeholder: SetupCopy.userNamePlaceholder, suffix: ":\(server.name)"))]
        if problem == .nameEmpty {
            parts.append(.notice(.refusal(AuthCopy.registrationProblem(.nameEmpty))))
        }
        parts.append(.field(SetupField(.newPassword, placeholder: SetupCopy.passwordPlaceholder, kind: .secure)))
        switch problem {
        case .passwordEmpty?:
            parts.append(.notice(.refusal(AuthCopy.registrationProblem(.passwordEmpty))))
        case .passwordWeak(let shortfall)?:
            parts.append(.notice(.refusal(SetupCopy.unmet(shortfall))))
        case .failed(.weakPassword)?:
            parts.append(.notice(.refusal(SetupCopy.weakPassword(server.name))))
        default:
            parts.append(.line(SetupLine(SetupCopy.passwordHelp, alignment: .leading)))
        }
        parts.append(.field(SetupField(.verifyPassword, placeholder: SetupCopy.verifyPasswordPlaceholder, kind: .secure)))
        switch problem {
        case .passwordsDiffer?:
            parts.append(.notice(.refusal(SetupCopy.passwordsDiffer)))
        case .nameTaken?, .nameInvalid?, .connection?, .failed?:
            if let problem, problem != .failed(.weakPassword) {
                parts.append(.notice(.weather(AuthCopy.registrationProblem(problem), [])))
            }
        case .passwordWeak?, .nameEmpty?, .passwordEmpty?, nil:
            break
        }
        if busy {
            parts.append(.notice(.status(AuthCopy.registering)))
        }
        return SetupPage(
            header: .serverTile(server), title: SetupCopy.createAccountTitle,
            body: .text(SetupCopy.runs(SetupCopy.createAccountBody(server.name), emphasising: server.name)), parts: parts,
            footer: footer(busy: busy, primary: SetupFooterButton(SetupCopy.continueButton, action: .register, isEnabled: !busy)), isBusy: busy)
    }

    /// A footer with Back (Cancel while busy) and `primary`, which runs while the page is busy unless `primaryRuns` says
    /// another of the page's requests is the one running.
    static func footer(busy: Bool, primary: SetupFooterButton?, primaryRuns: Bool = true) -> SetupFooter {
        SetupFooter(
            leading: busy ? SetupFooterButton(SetupCopy.cancelButton, action: .cancel) : SetupFooterButton(SetupCopy.backButton, action: .back),
            trailing: busy && primaryRuns ? primary?.running() : primary)
    }

    /// A notice other than a refusal of input, as a weather line with Try Again where the same request can work and
    /// the window knows which attempt failed (`SetupContext.retry`).
    static func weather(_ notice: SignInNotice, context: SetupContext) -> SetupNotice {
        switch notice {
        case .browserFailed, .callbackInvalid, .connection, .accountNotCreated, .codeExpired, .answerNotForThisSignIn,
            .authorizationServerTrouble, .browserSignInExpired, .signInMayHaveFinished:
            .weather(AuthCopy.notice(notice), context.retry == nil ? [] : [SetupLink(SetupCopy.tryAgain, action: .tryAgain)])
        default:
            .weather(AuthCopy.notice(notice), [])
        }
    }
}
