package import AppKit
internal import FabricAPI
internal import FabricAccount
internal import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricRuntime
package import FabricUI
internal import os

/// The window's sign-in (ES 1.4.3, EI 1.9): the setup window's pages (DESIGN 3.22) over the process's production sign-in
/// (`SignInComposition`: EI's `SignInFlows`, the account's creation through `AccountCreation` with the app's store step
/// and `CreationRecovery`), and the Create Account page when the user creates an account on a legacy server. Shown in place
/// of an account when the registry holds none. The test host's `signIn` line drives the same composition's model.
///
/// Every request goes through the process's one request coordinator with anonymous scope; browser stages (OAuth,
/// single sign-on) open the system sheet through `SystemWebAuthenticator`, whose callbacks that reach
/// `application(_:open:)` the composition hands over (`takeCallback(_:)`). Once the account exists and its row is
/// `active`, `created` gets its key: the runtime starts owning it on the registry's `accountsChanged`, and the window
/// shows it.
///
/// The surface follows its forms through Observation, applying a change at the next frame of the window's scheduler,
/// so a form switch never runs inside the model's own mutation.
///
/// ```swift
/// let surface = SignInSurface(
///     process: process, sessions: parts.webSessions, scheduler: window.scheduler, locale: parts.locale, options: parts.displayOptions
/// ) { key in await show(key) }
/// window.showForm(surface.controller)
/// ```
package final class SignInSurface: FrameClient {
    /// The device name the server lists for a Mac signed in by Fabric.
    package static let deviceName = SignInComposition.deviceName

    /// The sign-in form's model.
    package let model: SignInModel
    /// The browser sheet of OAuth and single sign-on.
    package let authenticator: SystemWebAuthenticator
    /// The controller the window shows: the sign-in form, or the registration form with its way back.
    package let controller = SignInContainer()
    /// The registration form, while the user creates an account.
    package private(set) var registration: RegistrationModel?
    /// The executor of every sign-in method.
    private let backend: any SignInBackend
    /// Creates the account of an issued session.
    private let accounts: any AccountCompleting
    /// The window's frames.
    private let scheduler: any FrameScheduling
    /// The OAuth sign-in a suite bundle asked for, until the server's methods are shown.
    private var automation = SignInAutomation.none
    /// The window's accessibility display settings, which every page of the sign-in draws with.
    private let options: DisplayOptionsSource
    /// The process's clock, which the registration's authentication sheet measures on.
    private let time: TimeSource
    /// Returns from the Add Account entry to its native sheet's parent.
    private let cancel: (() -> Void)?
    /// The credential form has given way to the account setup progress.
    private var showsCompletionProgress = false

    /// A sign-in over `process`'s coordinator, registry and Keychain, opening browser sheets through `sessions`, whose
    /// region pop-up starts at `locale`'s region (the window's `InterfaceParts.locale`), whose pages draw with the
    /// window's display settings `options` (its `InterfaceParts.displayOptions`), and reporting each created account to
    /// `created`.
    package init(
        process: AppProcess, sessions: any WebAuthSessionStarting, scheduler: any FrameScheduling, locale: Locale, options: DisplayOptionsSource,
        cancel: (() -> Void)? = nil, created: @escaping @MainActor (AccountKey) async -> Void
    ) {
        let authenticator = SystemWebAuthenticator(starter: sessions)
        let signIn = SignInComposition(environment: process.environment, authenticator: authenticator, deviceName: Self.deviceName, locale: locale, created: created)
        self.authenticator = authenticator
        self.scheduler = scheduler
        self.options = options
        self.cancel = cancel
        time = process.environment.time
        backend = signIn.backend
        accounts = signIn.accounts
        model = signIn.model
        controller.show(FormHosting.signIn(model, options: options, cancel: cancel), back: nil)
        observe()
    }

    /// Looks up `server` and, once its methods are shown, starts its OAuth sign-in (a suite bundle's ES-S1 run, where the
    /// owner only continues in the system browser sheet).
    package func startOAuth(on server: String) {
        automation = .waitingForMethods
        model.submitServer(server)
    }

    /// Fits the Add Account pages inside the window from which they opened.
    package func fitAddAccountSheet(in available: CGSize) {
        controller.title = SetupCopy.signInTitle
        controller.preferredContentSize = SetupPageHost.addAccountSize(in: available, width: SetupStageController.width)
    }

    /// Preserves the progress page while releasing the credential editor after sign-in.
    func showCompletionProgress(for account: AccountKey) {
        showsCompletionProgress = true
        let page = SetupPages.page(for: .signedIn(account), context: SetupContext(serverName: model.serverName))
        let progress = NSViewController()
        let content = SetupPageView(page: page, appIcon: NSApplication.shared.applicationIconImage, options: options)
        SetupPageHost.install(content, in: progress)
        controller.show(progress, back: nil)
    }

    /// Hands a URL that reached `application(_:open:)` to the waiting browser session; true when it took it.
    package func takeCallback(_ url: URL) -> Bool {
        authenticator.handleOpened(url)
    }

    /// One frame after the sign-in form changed: the registration form comes up or goes away.
    package func frame(_ tick: FrameTick) {
        guard !showsCompletionProgress else {
            return
        }
        let state = observe()
        if case .waitingForMethods = automation, case .choosing(let options, _) = state {
            automation = .none
            if options.oauth != nil {
                model.signInWithOAuth(.signIn)
            } else {
                Log.launch.error("the suite's sign-in server offers no OAuth sign-in")
            }
        }
        switch state {
        case .registrationRequested(let options):
            guard registration == nil else {
                return
            }
            let form = RegistrationModel(
                backend: backend, accounts: accounts, hosts: options.validationHosts, stages: UIAStageModel(time: time), deviceName: Self.deviceName)
            registration = form
            let server = model.serverName ?? options.homeserver.url.host() ?? options.homeserver.url.absoluteString
            let page = SetupRegistrationController(
                model: form, server: server, appIcon: NSApplication.shared.applicationIconImage, options: self.options, region: model.phoneRegion
            ) { [weak self] in
                self?.leaveRegistration()
            }
            controller.show(page, back: nil, advances: true, motion: self.options.options.motion)
        case .askingServer, .discovering, .confirmingServer, .choosing, .working, .showingDeviceGrant, .signedIn:
            guard registration != nil else {
                return
            }
            registration = nil
            controller.show(FormHosting.signIn(model, options: options, cancel: cancel), back: nil, advances: false, motion: options.options.motion)
        }
    }

    /// Leaves the registration form for the sign-in methods; a registration whose session exists keeps going.
    private func leaveRegistration() {
        registration?.cancel()
        model.returnFromRegistration()
    }

    /// Reads the sign-in state under observation, so its next change asks for a frame.
    @discardableResult
    private func observe() -> SignInState {
        withObservationTracking {
            model.state
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else {
                    return
                }
                self.scheduler.requestFrame(for: self)
            }
        }
    }
}

/// Whether the surface still has to start a suite's OAuth sign-in.
nonisolated private enum SignInAutomation {
    /// Nothing to start.
    case none
    /// Start OAuth when the server's methods are shown.
    case waitingForMethods
}

/// The sidebar's sign-in container: one form, filling it, and where Conversation › Back ⌘[ leads when the form leads
/// back somewhere. The form draws its own way back (the setup pages' quiet Back, DESIGN 3.22.1); the container draws no
/// button of its own.
package final class SignInContainer: NSViewController, NSMenuItemValidation {
    /// The form shown.
    package private(set) var form: NSViewController?
    /// Where Back leads.
    private var back: (() -> Void)?

    /// Builds the container.
    package override func loadView() {
        view = SetupPageHost.container()
    }

    /// Frames the form over the whole container.
    package override func viewDidLayout() {
        super.viewDidLayout()
        SetupPageHost.fill(form?.view, in: view)
    }

    /// Shows `controller`; Conversation › Back calls `back` when it is given.
    package func show(_ controller: NSViewController, back: (() -> Void)?, advances: Bool? = nil, motion: MotionSetting = .standard) {
        _ = view
        let direction: SetupPageDirection? = if let advances, form != nil, FormKit.window(of: view)?.isVisible == true {
            advances ? .forward : .backward
        } else {
            nil
        }
        let token = motion == .standard ? MotionToken.standard : .quick
        if let direction {
            SetupPageTransition.crossfade(on: view, direction: direction, duration: token.seconds, includeSlide: false)
        }
        removeForm()
        addChild(controller)
        view.addSubview(controller.view)
        form = controller
        self.back = back
        if let direction, motion == .standard {
            SetupPageTransition.slide(controller.view, direction: direction, duration: token.seconds, enabled: true)
        }
        view.needsLayout = true
    }

    /// Removes the displayed step and the navigation action it owned.
    func removeForm() {
        form?.view.removeFromSuperview()
        form?.removeFromParent()
        form = nil
        back = nil
    }

    /// Back: leaves the form.
    @objc package func goBack(_ sender: Any?) {
        back?()
    }

    /// Conversation › Back ⌘[ reaches the container while the sign-in page is shown, the menu's selector being
    /// `goBack(_:)`: enabled only while the form leads back somewhere, so on the first form it is disabled instead of
    /// enabled and doing nothing. While a sheet or alert is up on the window (DESIGN.md 3.29.2's "Under a sheet", Help ›
    /// Export Logs… for one) it is disabled too: AppKit searches the window's responder chain after the sheet's, and the
    /// container answers the item before the window's router, whose own sheet check never runs for it.
    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(goBack(_:)) else {
            return true
        }
        return back != nil && !isUnderSheet
    }

    /// Whether the container's window is the main window with a sheet up on it.
    private var isUnderSheet: Bool {
        viewIfLoaded.flatMap(ShellWindow.holding)?.isUnderSheet == true
    }
}
