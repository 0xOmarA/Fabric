package import AppKit
internal import FabricComponents
internal import FabricAPI
internal import FabricAccount
internal import FabricCore
package import FabricPresentation

/// The setup window's pages over the production sign-in (DESIGN 3.22): it shows `SetupPages`' page for the sign-in
/// model's state and the window's context, keeps what the fields hold, and carries out each control's action on the
/// model. A change of the model's state marks the view for layout, and the page is worked out again before the next
/// layout pass, so a page never changes inside the model's own mutation. It remembers the last method it started, which
/// Try Again repeats with what the fields hold then, and the text step 1 last looked up, so Continue on the callout of
/// that same text uses the server anyway instead of asking again.
///
/// ```swift
/// let setup = SetupFlowController(model: signIn.model, appIcon: NSApp.applicationIconImage, options: window.options)
/// container.show(setup, back: nil)
/// ```
package final class SetupFlowController: NSViewController {
    /// The sign-in model.
    package let model: SignInModel
    /// What the window knows besides the model's state.
    package private(set) var context: SetupContext
    /// The page view.
    package let pageView: SetupPageView
    /// Whether the model changed since the page was worked out.
    private var isStale = false
    /// Forgot Password?'s reset, while its pages show.
    package private(set) var reset: PasswordResetModel?
    /// Whether the currently displayed reset submitted its final password.
    private var showsFinalResetRequest = false
    /// Whether the reset's Verify Password differed at the last Continue.
    private var resetMismatch = false
    /// What step 1's field held at its last Continue, trimmed.
    private var lookedUpText: String?
    /// Returns from Add Account to the window that presented it.
    private let cancelAddAccount: (() -> Void)?

    /// A flow over `model`, with `appIcon` as step 1's header, drawn with the window's display settings `options`;
    /// `openedByAddAccount` makes step 1's leading button Cancel.
    package init(
        model: SignInModel, appIcon: NSImage?, options: DisplayOptionsSource, openedByAddAccount: Bool = false, cancelAddAccount: (() -> Void)? = nil
    ) {
        self.model = model
        self.cancelAddAccount = cancelAddAccount
        context = SetupContext(openedByAddAccount: openedByAddAccount, region: model.phoneRegion)
        pageView = SetupPageView(page: SetupPages.page(for: model.state, context: context), appIcon: appIcon, options: options)
        super.init(nibName: nil, bundle: nil)
        pageView.onAction = { [weak self] action in
            self?.perform(action)
        }
        pageView.onEdit = { [weak self] field, text in
            self?.edit(field, text: text)
        }
        refresh()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The page view is the controller's view.
    override package func loadView() {
        SetupPageHost.install(pageView, in: self, size: SetupPageView.contentSize)
    }

    /// Escape presses the visible dismissal or Back action in an Add Account sheet.
    override package func cancelOperation(_ sender: Any?) {
        guard context.openedByAddAccount else {
            return
        }
        pageView.leadingButton?.performClick(sender)
    }

    /// Works the page out again when the model changed.
    override package func viewWillLayout() {
        super.viewWillLayout()
        if isStale {
            refresh()
        }
    }

    /// The page of the model's state now, observed so its next change marks the view stale.
    package func refresh() {
        isStale = false
        let reset = reset
        let state = withObservationTracking {
            _ = reset?.state
            return model.state
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.isStale = true
                self?.pageView.needsLayout = true
            }
        }
        context.serverName = model.serverName ?? context.serverName
        context.enteredUser = model.enteredUser?.rawValue
        if case .askingServer = state {
            context.route = .methods
            context.retry = nil
            context.unfilled = nil
            context.withdrawnResetServer = nil
            self.reset = nil
        }
        if context.route == .reset, showsFinalResetRequest, let reset, case .askingContact(.notOffered) = reset.state {
            context.withdrawnResetServer = context.serverName
        }
        showsFinalResetRequest = Self.isSubmittingNewPassword(reset?.state)
        pageView.show(page(for: state))
    }

    /// The page of `state` in the window's context: Forgot Password?'s page while the reset shows, otherwise the sign-in
    /// state's.
    private func page(for state: SignInState) -> SetupPage {
        if context.route == .reset, let reset {
            return SetupResetPages.page(
                reset.state, media: reset.media, server: SetupServer(name: context.serverName ?? ""), context: context, mismatch: resetMismatch)
        }
        return SetupPages.page(for: state, context: context)
    }

    /// Keeps a field's text and redraws the page, whose Continue and region pop-up follow what was typed; the field
    /// being edited stays in the window, so typing goes on.
    package func edit(_ field: SetupFieldID, text: String) {
        context.values[field] = text
        if context.unfilled == field {
            context.unfilled = nil
        }
        pageView.show(page(for: model.state))
    }

    /// Carries out `action` on the model or the window.
    package func perform(_ action: SetupAction) {
        switch action {
        case .submitServer:
            submitServer()
        case .useServerAnyway:
            model.useServerAnyway()
        case .tryAgain:
            if let retry = context.retry, retry != .tryAgain {
                perform(retry)
            }
        case .changeServer:
            model.changeServer()
            pageView.field(.server)?.selectText(nil)
        case .chooseRegion(let region):
            context.region = region
            model.phoneRegion = region
            pageView.show(page(for: model.state))
        case .signInWithPassword:
            if let empty = emptyPasswordField() {
                context.unfilled = empty
                model.dismissNotice()
                pageView.show(page(for: model.state))
                return
            }
            context.unfilled = nil
            attempt(action)
            model.signIn(user: context.enteredUser ?? context.values[.account] ?? "", password: context.values[.password] ?? "")
        case .continueWithOAuth:
            attempt(action)
            model.signInWithOAuth(.signIn)
        case .singleSignOn(let choice):
            attempt(action)
            model.signIn(singleSignOn: choice)
        case .signInWithAnotherDevice:
            attempt(action)
            model.signInWithAnotherDevice()
        case .createAccount:
            createAccount()
        case .openSignInCode:
            show(.signInCode)
        case .submitSignInCode:
            guard context.holdsText(.signInCode) else {
                context.unfilled = .signInCode
                pageView.show(page(for: model.state))
                return
            }
            context.unfilled = nil
            attempt(action)
            model.signIn(code: context.values[.signInCode] ?? "")
        case .openGuest:
            show(.guest)
        case .continueAsGuest:
            attempt(action)
            model.continueAsGuest(name: context.values[.guestName] ?? "")
        case .back:
            back()
        case .cancel:
            if context.route == .reset, let reset {
                reset.cancel()
            } else if case .askingServer = model.state, let cancelAddAccount {
                cancelAddAccount()
            } else {
                model.cancel()
            }
        case .forgotPassword, .requestReset, .submitResetCode, .resetPassword, .resend, .toggleSignOutOthers, .signInAfterReset:
            performReset(action)
        case .learnMore(let address):
            if let url = URL(string: address), url.scheme == "https" || url.scheme == "http" {
                NSWorkspace.shared.open(url)
            }
        // First run's actions belong to `FirstRunController`, which the window shows once the account is signed in.
        case .register, .skipStep, .verifyWithAnotherDevice, .verifyWithRecoveryKey, .copyRecoveryKey, .saveRecoveryKey, .keyWasSaved, .submitRecoveryKey, .makeRecoveryKey,
            .turnOnNotifications, .allowBackgroundItem, .finish, .submitStage, .toggleAgreement:
            break
        }
    }

    /// Step 1's Continue: looks up what the field holds, or, on the callout of the text just looked up, uses that server
    /// anyway, since asking again would give the same callout.
    private func submitServer() {
        let text = (context.values[.server] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if case .confirmingServer = model.state, text == lookedUpText {
            model.useServerAnyway()
            return
        }
        lookedUpText = text
        model.submitServer(text)
    }

    /// The first field the password sign-in needs that holds no text: the account, when step 1 gave no Matrix ID, then
    /// the password.
    private func emptyPasswordField() -> SetupFieldID? {
        if context.enteredUser == nil, !context.holdsText(.account) {
            return .account
        }
        return context.holdsText(.password) ? nil : .password
    }

    /// Remembers `action` as the attempt Try Again repeats.
    private func attempt(_ action: SetupAction) {
        context.retry = action
    }

    /// Carries out one of Forgot Password?'s actions (DESIGN 3.22.8).
    private func performReset(_ action: SetupAction) {
        switch action {
        case .forgotPassword:
            if let withdrawn = context.withdrawnResetServer, withdrawn == context.serverName {
                return
            }
            reset = model.makePasswordReset()
            resetMismatch = false
            showsFinalResetRequest = false
            if reset != nil {
                show(.reset)
            }
        case .requestReset:
            guard let reset else {
                return
            }
            guard context.holdsText(.resetContact) else {
                context.unfilled = .resetContact
                pageView.show(page(for: model.state))
                return
            }
            context.unfilled = nil
            let text = context.values[.resetContact] ?? ""
            if reset.media == .phone || (reset.media == .emailAndPhone && SignInIdentifier.readsAsNumber(text)) {
                reset.request(phone: text, country: context.region?.code ?? "")
            } else {
                reset.request(email: text)
            }
        case .submitResetCode:
            if case .followingLink? = reset?.state {
                reset?.continueAfterLink()
            } else {
                reset?.submit(code: context.values[.code] ?? "")
            }
        case .resetPassword:
            let typed = context.values[.newPassword] ?? ""
            resetMismatch = !typed.isEmpty && typed != (context.values[.verifyPassword] ?? "")
            if resetMismatch {
                pageView.show(page(for: model.state))
            } else {
                reset?.reset(newPassword: typed, otherSessions: context.signsOutOtherDevices ? .signOut : .keep)
                showsFinalResetRequest = Self.isSubmittingNewPassword(reset?.state)
            }
        case .resend:
            reset?.resend()
        case .toggleSignOutOthers:
            context.signsOutOtherDevices.toggle()
            pageView.show(page(for: model.state))
        case .signInAfterReset:
            if context.enteredUser == nil {
                context.values[.account] = context.values[.resetContact]
                pageView.apply([.account: context.values[.resetContact] ?? ""])
            }
            context.values[.password] = ""
            pageView.apply([.password: ""])
            reset = nil
            show(.methods)
        default:
            break
        }
    }

    /// Create Account… by the route the server's options give (DESIGN 3.22.5).
    private func createAccount() {
        guard case .choosing(let options, _) = model.state else {
            return
        }
        switch options.accountCreation {
        case .oauth?:
            attempt(.createAccount)
            model.signInWithOAuth(.signUp)
        case .singleSignOn?:
            attempt(.createAccount)
            model.createAccountInBrowser()
        case .legacyRegistration?:
            model.requestRegistration()
        case nil:
            break
        }
    }

    /// Whether the displayed reset is awaiting the final password submission response.
    private static func isSubmittingNewPassword(_ state: PasswordResetState?) -> Bool {
        if case .resetting? = state {
            return true
        }
        return false
    }

    /// Whether `state` is the reset's first page.
    private static func isFirstStep(_ state: PasswordResetState) -> Bool {
        if case .askingContact = state {
            return true
        }
        return false
    }

    /// Shows `route`'s page of the method page's family.
    private func show(_ route: SetupRoute) {
        context.route = route
        context.unfilled = nil
        refresh()
    }

    /// Back: from an uncommon way in to the method page, from Create Account to the methods, from the method page to
    /// step 1.
    private func back() {
        if context.route == .reset, let reset, reset.state != .askingContact(nil), !Self.isFirstStep(reset.state) {
            reset.startOver()
            return
        }
        if context.route != .methods {
            reset = nil
            show(.methods)
            return
        }
        switch model.state {
        case .registrationRequested: model.returnFromRegistration()
        case .choosing: model.chooseAnotherServer()
        default: model.cancel()
        }
    }
}
