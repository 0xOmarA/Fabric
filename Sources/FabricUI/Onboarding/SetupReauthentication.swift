package import AppKit
internal import FabricComponents
internal import FabricAPI
internal import FabricAccount
package import FabricPresentation

/// Which of the re-authentication page's methods runs (DESIGN 3.22.10).
nonisolated package enum ReauthAttempt: Sendable, Equatable {
    /// The password: the primary carries the spinner.
    case password
    /// A browser method (OAuth or single sign-on): the status line under the buttons spins.
    case browser
}

/// The re-authentication sheet of a soft-logged-out account as a page of the sign-in window (DESIGN 3.22.10), drawn as
/// Slack's sign-in page is: the server's tile, "Sign in again", the reassurance as the body, the server's browser
/// buttons over the "OR" divider and the password field with the aubergine Sign In under it, a wrong password refused
/// under its field and every other notice a grey weather line. While an attempt runs the page is busy, with Cancel at
/// the column's foot, which stops it; a page in a sheet (`closes`) has Cancel there while it waits for a method too,
/// which closes the sheet. Every method comes from the server's options, as on the method page.
///
/// ```swift
/// let page = SetupReauthPages.page(model.state, options: model.options, server: server, context: context, attempt: nil, closes: true, account: "@noor:example.org")
/// ```
nonisolated package enum SetupReauthPages {
    /// The page of `state` over `options` for `server`; `attempt` names the method that runs while the state is
    /// `working`, and `closes` says whether the page is a sheet's that its Cancel closes while no method runs.
    package static func page(
        _ state: ReauthState, options: SignInOptions, server: SetupServer, context: SetupContext, attempt: ReauthAttempt?, closes: Bool = false, account: String
    ) -> SetupPage {
        switch state {
        case .choosing(let notice):
            return methodsPage(options: options, server: server, notice: notice, attempt: nil, context: context, closes: closes, account: account)
        case .working:
            return methodsPage(options: options, server: server, notice: nil, attempt: attempt ?? .password, context: context, closes: closes, account: account)
        case .checking(let step):
            return methodsPage(
                options: options, server: server, notice: nil, attempt: attempt ?? .password, checking: step, context: context, closes: closes, account: account)
        case .resumed:
            return SetupPage(header: .success, title: AuthCopy.reauthTitle, body: .plain(AuthCopy.reauthResumed), footer: .empty)
        case .deviceReplaced:
            let reason = AuthCopy.reauthReplaced(for: account)
            return SetupPage(
                header: .serverTile(server), title: AuthCopy.reauthTitle, parts: [.notice(.weather(reason, []))],
                footer: SetupFooter(trailing: closes ? SetupFooterButton(SetupCopy.done, action: .finish) : nil))
        case .notNeeded:
            return SetupPage(header: .success, title: AuthCopy.reauthTitle, body: .plain(AuthCopy.reauthNotNeeded), footer: .empty)
        }
    }

    /// The methods: the browser buttons, the divider, the password field with its refusal, the notice, Sign In, and
    /// Cancel while a method runs or while the page is a sheet's (`closes`).
    private static func methodsPage(
        options: SignInOptions, server: SetupServer, notice: ReauthNotice?, attempt: ReauthAttempt?, checking: SignInFinishStep? = nil,
        context: SetupContext, closes: Bool, account: String
    ) -> SetupPage {
        let busy = attempt != nil
        var parts: [SetupPart] = MethodPage.browserMethods(of: options, server: server).map(SetupPart.method)
        let hasButtons = !parts.isEmpty
        let refusal = passwordRefusal(notice, options: options, context: context)
        let weather = refusal == nil ? notice.map { SetupNotice.weather(AuthCopy.reauthNotice($0), []) } : nil
        if let checking {
            parts.append(.notice(.status(checking == .finishing ? SetupCopy.checkingDevice : SetupCopy.finishingAgain(server.name))))
        } else if attempt == .browser {
            parts.append(.notice(.status(SetupCopy.continueInTheBrowser)))
        } else if let weather, !options.password {
            parts.append(.notice(weather))
        }
        if options.password {
            if hasButtons {
                parts.append(.divider)
            }
            parts.append(.field(SetupField(.password, placeholder: SetupCopy.passwordPlaceholder, kind: .secure)))
            if attempt == .password, checking == nil {
                parts.append(.notice(.status(AuthCopy.signingIn)))
            } else if let refusal {
                parts.append(.notice(.refusal(refusal)))
            } else if let weather, attempt == nil {
                parts.append(.notice(weather))
            }
        }
        let signIn = options.password ? SetupFooterButton(SetupCopy.signIn, action: .signInWithPassword) : nil
        let primary = attempt == .password ? signIn?.running() : signIn
        // The page always names the account it signs in again (C-171: without one it said 'the same user', which two
        // accounts of one server share).
        let reassurance = SetupBody.accountDetails(SetupCopy.runs(AuthCopy.reauthExplanation(for: account), emphasising: account))
        return SetupPage(
            header: .serverTile(server), title: AuthCopy.reauthTitle, body: reassurance, parts: parts,
            footer: SetupFooter(leading: busy || closes ? SetupFooterButton(SetupCopy.cancelButton, action: .cancel) : nil, trailing: primary), isBusy: busy,
            refusalShakes: refusal != nil && context.unfilled == nil)
    }

    /// The refusal under the password: the sentence that asks for it when Sign In found it empty, or the wrong
    /// password's.
    private static func passwordRefusal(_ notice: ReauthNotice?, options: SignInOptions, context: SetupContext) -> String? {
        guard options.password else {
            return nil
        }
        if context.unfilled == .password {
            return SetupCopy.enterPassword
        }
        switch notice {
        case .signIn(.wrongCredentials)?, .signIn(.wrongCredentialsForNumber)?: return SetupCopy.wrongPassword
        default: return nil
        }
    }
}

/// The re-authentication sheet (DESIGN 3.22.10, ES 1.4.5) over `ReauthenticationModel`: `SetupReauthPages`' page drawn by
/// `SetupPageView` in a 520 pt sheet as tall as its page, in light and dark. Sign In over an empty password refuses the
/// field and sends nothing; each method button starts its attempt, and Cancel stops the one that runs, or, with no
/// attempt running, closes the sheet through `close` (a controller without `close` shows Cancel only while an attempt
/// runs). A change of the model's state marks the view for layout, and the page is worked out again before the next
/// layout pass.
///
/// ```swift
/// let sheet = FormHosting.dialogWindow(SetupReauthenticationController(model: model, options: window.options) { closeForm() })
/// ```
package final class SetupReauthenticationController: NSViewController {
    /// The re-authentication model.
    package let model: ReauthenticationModel
    /// The page view.
    package let pageView: SetupPageView
    /// The server the page names: the homeserver's host.
    private let server: SetupServer
    /// The account whose session asks for another sign-in.
    private let account: String
    /// The password field's text and the refusal of an empty one.
    private var context: SetupContext
    /// The method that runs, while one does.
    private var attempt: ReauthAttempt?
    /// Closes the sheet, when the page is a sheet's.
    private let close: (() -> Void)?
    /// Whether the model changed since the page was worked out.
    private var isStale = false

    /// A sheet over `model`, drawn with the window's display settings `options`, whose Cancel, while no attempt runs,
    /// calls `close`.
    package init(model: ReauthenticationModel, options: DisplayOptionsSource, account: String, close: (() -> Void)? = nil) {
        self.model = model
        self.close = close
        self.account = account
        let url = model.options.homeserver.url
        server = SetupServer(name: url.host() ?? url.absoluteString)
        context = SetupContext(serverName: server.name)
        pageView = SetupPageView(
            page: SetupReauthPages.page(model.state, options: model.options, server: server, context: context, attempt: nil, closes: close != nil, account: account), appIcon: nil,
            options: options)
        super.init(nibName: nil, bundle: nil)
        pageView.onAction = { [weak self] action in
            self?.perform(action)
        }
        pageView.onEdit = { [weak self] field, text in
            self?.edit(field, text: text)
        }
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The page view is the controller's view, as tall as its page.
    override package func loadView() {
        SetupPageHost.install(pageView, in: self)
        refresh()
        SetupSheetSize.fit(pageView, width: SetupStageController.width, in: self)
    }

    /// Works the page out again when the model changed.
    override package func viewWillLayout() {
        super.viewWillLayout()
        if isStale {
            refresh()
        }
    }

    /// The page of the model's state now, observed so its next change marks the view stale.
    private func refresh() {
        isStale = false
        _ = withObservationTracking {
            model.state
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.isStale = true
                self?.pageView.needsLayout = true
            }
        }
        show()
    }

    /// Draws the page of the model's state; its title is the sheet window's title, for the Window menu and VoiceOver.
    private func show() {
        switch model.state {
        case .working, .checking: break
        case .deviceReplaced:
            attempt = nil
            context.values[.password] = nil
            pageView.apply([.password: ""])
        case .choosing, .resumed, .notNeeded: attempt = nil
        }
        pageView.show(SetupReauthPages.page(model.state, options: model.options, server: server, context: context, attempt: attempt, closes: close != nil, account: account))
        title = pageView.page.title
    }

    /// Keeps the password's text; typing into it takes down the refusal that asked for it.
    private func edit(_ field: SetupFieldID, text: String) {
        context.values[field] = text
        if context.unfilled == field {
            context.unfilled = nil
        }
        show()
    }

    /// Escape, wherever the focus is in the sheet: Cancel.
    override package func cancelOperation(_ sender: Any?) {
        perform(.cancel)
    }

    /// Sign In re-authenticates with the password (or refuses it empty), a browser button with its method, and Cancel
    /// stops the attempt that runs, or closes the sheet when none runs.
    package func perform(_ action: SetupAction) {
        switch action {
        case .finish:
            if case .deviceReplaced = model.state {
                close?()
            }
            return
        case .signInWithPassword:
            guard context.holdsText(.password) else {
                context.unfilled = .password
                show()
                return
            }
            context.unfilled = nil
            attempt = .password
            model.reauthenticate(password: context.values[.password] ?? "")
        case .continueWithOAuth:
            attempt = .browser
            model.reauthenticateWithOAuth()
        case .singleSignOn(let choice):
            attempt = .browser
            model.reauthenticate(singleSignOn: choice)
        case .cancel:
            switch model.state {
            case .working, .checking:
                model.cancel()
            case .choosing, .resumed, .deviceReplaced, .notNeeded:
                close?()
                return
            }
        default:
            return
        }
        show()
    }
}
