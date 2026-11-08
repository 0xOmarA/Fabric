package import AppKit
internal import FabricAPI
internal import FabricCore
internal import Observation

/// The setup window's pages over the production sign-in (DESIGN 3.22): it shows `SetupPages`' page for the sign-in
/// model's state and the window's context, keeps what the fields hold, and carries out each control's action on the
/// model. A change of the model's state marks the view for layout, and the page is worked out again before the next
/// layout pass, so a page never changes inside the model's own mutation.
///
/// ```swift
/// let setup = SetupFlowController(model: signIn.model, appIcon: NSApp.applicationIconImage)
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

    /// A flow over `model`, with `appIcon` as step 1's header; `openedByAddAccount` makes step 1's leading button Cancel.
    package init(model: SignInModel, appIcon: NSImage?, openedByAddAccount: Bool = false) {
        self.model = model
        context = SetupContext(openedByAddAccount: openedByAddAccount, region: model.phoneRegion)
        pageView = SetupPageView(page: SetupPages.page(for: model.state, context: context), appIcon: appIcon)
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
        view = pageView
        preferredContentSize = SetupPageView.contentSize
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
        let state = withObservationTracking {
            model.state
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
        }
        pageView.show(SetupPages.page(for: state, context: context))
    }

    /// Keeps a field's text and redraws the page, whose Continue and region pop-up follow what was typed.
    private func edit(_ field: SetupFieldID, text: String) {
        context.values[field] = text
        pageView.show(SetupPages.page(for: model.state, context: context))
    }

    /// Carries out `action` on the model or the window.
    package func perform(_ action: SetupAction) {
        switch action {
        case .submitServer, .useServerAnyway, .tryAgain:
            if case .choosing = model.state, action == .tryAgain {
                break
            }
            model.submitServer(context.values[.server] ?? "")
        case .changeServer:
            model.cancel()
            pageView.field(.server)?.selectText(nil)
        case .signInWithPassword:
            model.signIn(user: context.enteredUser ?? context.values[.account] ?? "", password: context.values[.password] ?? "")
        case .continueWithOAuth:
            model.signInWithOAuth(.signIn)
        case .singleSignOn(let choice):
            model.signIn(singleSignOn: choice)
        case .signInWithAnotherDevice:
            model.signInWithAnotherDevice()
        case .createAccount:
            createAccount()
        case .openSignInCode:
            show(.signInCode)
        case .submitSignInCode:
            model.signIn(code: context.values[.signInCode] ?? "")
        case .openGuest:
            show(.guest)
        case .continueAsGuest:
            model.continueAsGuest(name: context.values[.guestName] ?? "")
        case .back:
            back()
        case .cancel:
            model.cancel()
        case .learnMore(let address):
            if let url = URL(string: address), url.scheme == "https" || url.scheme == "http" {
                NSWorkspace.shared.open(url)
            }
        case .forgotPassword, .register, .skipStep, .verifyWithAnotherDevice, .verifyWithRecoveryKey, .copyRecoveryKey, .saveRecoveryKey, .keyWasSaved,
            .turnOnNotifications, .allowBackgroundItem, .finish:
            break
        }
    }

    /// Create Account… by the route the server's options give (DESIGN 3.22.5).
    private func createAccount() {
        guard case .choosing(let options, _) = model.state else {
            return
        }
        switch options.accountCreation {
        case .oauth?: model.signInWithOAuth(.signUp)
        case .singleSignOn?: model.createAccountInBrowser()
        case .legacyRegistration?: model.requestRegistration()
        case nil: break
        }
    }

    /// Shows `route`'s page of the method page's family.
    private func show(_ route: SetupRoute) {
        context.route = route
        pageView.show(SetupPages.page(for: model.state, context: context))
    }

    /// Back: from an uncommon way in to the method page, from Create Account to the methods, from the method page to
    /// step 1.
    private func back() {
        if context.route != .methods {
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
