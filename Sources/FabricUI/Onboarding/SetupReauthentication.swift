package import AppKit
internal import FabricAPI
internal import FabricAccount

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
/// under its field and every other notice a grey weather line. Cancel sits at the column's foot on every methods page,
/// so the sheet never holds the window, even on a server that offers no method: it closes the sheet, or, while an
/// attempt runs and the page is busy, stops the attempt. Every method comes from the server's options, as on the
/// method page.
///
/// ```swift
/// let page = SetupReauthPages.page(model.state, options: model.options, server: server, context: context, attempt: nil)
/// ```
nonisolated package enum SetupReauthPages {
    /// The page of `state` over `options` for `server`; `attempt` names the method that runs while the state is
    /// `working`.
    package static func page(_ state: ReauthState, options: SignInOptions, server: SetupServer, context: SetupContext, attempt: ReauthAttempt?) -> SetupPage {
        switch state {
        case .choosing(let notice):
            return methodsPage(options: options, server: server, notice: notice, attempt: nil, context: context)
        case .working:
            return methodsPage(options: options, server: server, notice: nil, attempt: attempt ?? .password, context: context)
        case .resumed:
            return SetupPage(header: .success, title: AuthCopy.reauthTitle, body: .plain(AuthCopy.reauthResumed), footer: .empty)
        case .deviceReplaced:
            return SetupPage(
                header: .serverTile(server), title: AuthCopy.reauthTitle, parts: [.notice(.weather(AuthCopy.reauthReplaced, []))], footer: .empty)
        case .notNeeded:
            return SetupPage(header: .success, title: AuthCopy.reauthTitle, body: .plain(AuthCopy.reauthNotNeeded), footer: .empty)
        }
    }

    /// The methods: the browser buttons, the divider, the password field with its refusal, the notice, Cancel and Sign
    /// In.
    private static func methodsPage(
        options: SignInOptions, server: SetupServer, notice: ReauthNotice?, attempt: ReauthAttempt?, context: SetupContext
    ) -> SetupPage {
        let busy = attempt != nil
        var parts: [SetupPart] = MethodPage.browserMethods(of: options, server: server).map(SetupPart.method)
        let hasButtons = !parts.isEmpty
        let refusal = passwordRefusal(notice, options: options, context: context)
        let weather = refusal == nil ? notice.map { SetupNotice.weather(AuthCopy.reauthNotice($0), []) } : nil
        if attempt == .browser {
            parts.append(.notice(.status(SetupCopy.continueInTheBrowser)))
        } else if let weather, !options.password {
            parts.append(.notice(weather))
        }
        if options.password {
            if hasButtons {
                parts.append(.divider)
            }
            parts.append(.field(SetupField(.password, placeholder: SetupCopy.passwordPlaceholder, kind: .secure)))
            if attempt == .password {
                parts.append(.notice(.status(AuthCopy.signingIn)))
            } else if let refusal {
                parts.append(.notice(.refusal(refusal)))
            } else if let weather, attempt == nil {
                parts.append(.notice(weather))
            }
        }
        let signIn = options.password ? SetupFooterButton(SetupCopy.signIn, action: .signInWithPassword) : nil
        let primary = attempt == .password ? signIn?.running() : signIn
        return SetupPage(
            header: .serverTile(server), title: AuthCopy.reauthTitle, body: .plain(AuthCopy.reauthExplanation), parts: parts,
            footer: SetupFooter(leading: SetupFooterButton(SetupCopy.cancelButton, action: .cancel), trailing: primary), isBusy: busy,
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
/// field and sends nothing; each method button starts its attempt. Cancel (and Escape, which presses it) stops the
/// attempt that runs, and otherwise closes the sheet through `close`, leaving the account soft logged out with its
/// banner (DESIGN 3.22.10). A change of the model's state marks the view for layout, and the page is worked out again
/// before the next layout pass.
///
/// ```swift
/// window.contentViewController = SetupReauthenticationController(model: model) { window.close() }
/// ```
package final class SetupReauthenticationController: NSViewController {
    /// The re-authentication model.
    package let model: ReauthenticationModel
    /// The page view.
    package let pageView: SetupPageView
    /// The server the page names: the homeserver's host.
    private let server: SetupServer
    /// The password field's text and the refusal of an empty one.
    private var context: SetupContext
    /// The method that runs, while one does.
    private var attempt: ReauthAttempt?
    /// Whether the model changed since the page was worked out.
    private var isStale = false
    /// Closes the sheet.
    private let close: () -> Void

    /// A sheet over `model`, which `close` closes.
    package init(model: ReauthenticationModel, close: @escaping () -> Void = {}) {
        self.model = model
        self.close = close
        let url = model.options.homeserver.url
        server = SetupServer(name: url.host() ?? url.absoluteString)
        context = SetupContext(serverName: server.name)
        pageView = SetupPageView(page: SetupReauthPages.page(model.state, options: model.options, server: server, context: context, attempt: nil), appIcon: nil)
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
        view = pageView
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
        if case .working = model.state {} else {
            attempt = nil
        }
        pageView.show(SetupReauthPages.page(model.state, options: model.options, server: server, context: context, attempt: attempt))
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
    /// stops the attempt that runs, or closes the sheet while none does.
    package func perform(_ action: SetupAction) {
        switch action {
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
            guard case .working = model.state else {
                model.cancel()
                close()
                return
            }
            model.cancel()
        default:
            return
        }
        show()
    }
}
