package import AppKit
internal import FabricAPI
internal import FabricAccount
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

    /// A sign-in over `process`'s coordinator, registry and Keychain, opening browser sheets through `sessions`, whose
    /// region pop-up starts at `locale`'s region (the window's `InterfaceParts.locale`), whose pages draw with the
    /// window's display settings `options` (its `InterfaceParts.displayOptions`), and reporting each created account to
    /// `created`.
    package init(
        process: AppProcess, sessions: any WebAuthSessionStarting, scheduler: any FrameScheduling, locale: Locale, options: DisplayOptionsSource,
        created: @escaping @MainActor (AccountKey) async -> Void
    ) {
        let authenticator = SystemWebAuthenticator(starter: sessions)
        let signIn = SignInComposition(environment: process.environment, authenticator: authenticator, deviceName: Self.deviceName, locale: locale, created: created)
        self.authenticator = authenticator
        self.scheduler = scheduler
        self.options = options
        backend = signIn.backend
        accounts = signIn.accounts
        model = signIn.model
        controller.show(FormHosting.signIn(model, options: options), back: nil)
        observe()
    }

    /// Looks up `server` and, once its methods are shown, starts its OAuth sign-in (a suite bundle's ES-S1 run, where the
    /// owner only continues in the system browser sheet).
    package func startOAuth(on server: String) {
        automation = .waitingForMethods
        model.submitServer(server)
    }

    /// Hands a URL that reached `application(_:open:)` to the waiting browser session; true when it took it.
    package func takeCallback(_ url: URL) -> Bool {
        authenticator.handleOpened(url)
    }

    /// One frame after the sign-in form changed: the registration form comes up or goes away.
    package func frame(_ tick: FrameTick) {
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
                backend: backend, accounts: accounts, hosts: options.validationHosts, stages: UIAStageModel(), deviceName: Self.deviceName)
            registration = form
            let server = model.serverName ?? options.homeserver.url.host() ?? options.homeserver.url.absoluteString
            let page = SetupRegistrationController(
                model: form, server: server, appIcon: NSApplication.shared.applicationIconImage, options: self.options, region: model.phoneRegion
            ) { [weak self] in
                self?.leaveRegistration()
            }
            controller.show(page, back: nil)
        case .askingServer, .discovering, .confirmingServer, .choosing, .working, .showingDeviceGrant, .signedIn:
            guard registration != nil else {
                return
            }
            registration = nil
            controller.show(FormHosting.signIn(model, options: options), back: nil)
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

/// The sidebar's sign-in container: one form, with a Back button above it when the form leads back somewhere.
package final class SignInContainer: NSViewController, NSMenuItemValidation {
    /// The form shown.
    package private(set) var form: NSViewController?
    /// The Back button, shown while `back` is set.
    package let backButton = NSButton(title: AppCopy.back, target: nil, action: nil)
    /// Where Back leads.
    private var back: (() -> Void)?

    /// Builds the container and its Back button.
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 600))
        backButton.bezelStyle = .push
        backButton.target = self
        backButton.action = #selector(goBack(_:))
        backButton.isHidden = true
        container.addSubview(backButton)
        view = container
    }

    /// Frames the Back button on top and the form below it.
    package override func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        let top: CGFloat = backButton.isHidden ? 0 : 36
        backButton.frame = NSRect(x: 12, y: bounds.height - 32, width: 80, height: 28)
        form?.view.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - top, 0))
    }

    /// Shows `controller`, with a Back button calling `back` when it is given.
    package func show(_ controller: NSViewController, back: (() -> Void)?) {
        _ = view
        form?.view.removeFromSuperview()
        form?.removeFromParent()
        addChild(controller)
        view.addSubview(controller.view)
        form = controller
        self.back = back
        backButton.isHidden = back == nil
        view.needsLayout = true
    }

    /// Back: leaves the form.
    @objc package func goBack(_ sender: Any?) {
        back?()
    }

    /// Conversation › Back ⌘[ reaches the container while the sign-in page is shown, the menu's selector being its
    /// Back button's: enabled only while the form leads back somewhere, so on the first form it is disabled instead of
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
