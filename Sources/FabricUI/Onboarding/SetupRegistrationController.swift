package import AppKit
internal import FabricComponents
package import FabricPresentation

/// The setup window's Create Account page over the legacy registration form (DESIGN 3.22.6): the user name with the
/// server inside its trailing end, the new password pair with its help line or the refusal of what was typed, and the
/// quiet Back and the aubergine Continue. While the server's UIA stages ask, each stage is a page of the same page view
/// (`SetupStagePages`, 3.22.12), drawn on the page's `cardBackground` as every sign-in step is, never a form over the
/// window's aubergine field; a stage's Back ends the exchange and brings the Create Account page back, and the page's
/// own Back leaves registration for the method page.
///
/// ```swift
/// let page = SetupRegistrationController(model: form, server: "example.org", appIcon: icon, options: window.options) { leaveRegistration() }
/// ```
package final class SetupRegistrationController: NSViewController {
    /// The registration form.
    package let model: RegistrationModel
    /// The server the page names.
    private let server: SetupServer
    /// Leaves registration.
    private let leave: () -> Void
    /// The page view.
    package let pageView: SetupPageView
    /// The Create Account fields' text.
    private var context = SetupContext()
    /// The stage pages' state and actions.
    private let stages: SetupStageDriver
    /// Whether the model changed since the page was worked out.
    private var isStale = false

    /// The page over `model` for the server named `server`, drawn with the window's display settings `options`, calling
    /// `leave` for Back, dialling a stage's phone number from `region` until its pop-up says otherwise and opening a
    /// stage's policies through `open`.
    package init(
        model: RegistrationModel, server: String, appIcon: NSImage?, options: DisplayOptionsSource, region: PhoneRegion? = PhoneRegion(.current),
        open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }, leave: @escaping () -> Void
    ) {
        self.model = model
        self.server = SetupServer(name: server)
        self.leave = leave
        context.serverName = server
        stages = SetupStageDriver(model: model.stages, form: .registration(SetupServer(name: server)), region: region, open: open)
        pageView = SetupPageView(
            page: SetupPages.createAccountPage(server: SetupServer(name: server), problem: nil, busy: false, context: context), appIcon: appIcon, options: options)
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

    /// The page view is the controller's view.
    override package func loadView() {
        SetupPageHost.install(pageView, in: self, size: SetupPageView.contentSize)
        refresh()
    }

    /// Works the page out again when the model changed.
    override package func viewWillLayout() {
        super.viewWillLayout()
        if isStale {
            refresh()
        }
    }

    /// The page, observed so the next change of the form or its stages marks the view stale.
    private func refresh() {
        isStale = false
        _ = withObservationTracking {
            (model.state, model.stages.state)
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.isStale = true
                self?.pageView.needsLayout = true
            }
        }
        show()
    }

    /// Draws the stage that asks, or the Create Account page with the form's problem or its busy state.
    private func show() {
        pageView.show(currentPage)
    }

    /// The stage page while a stage asks, otherwise the Create Account page.
    package var currentPage: SetupPage {
        if showsStage, let stage = stages.page(for: model.stages.state) {
            return stage
        }
        let problem: RegistrationProblem? = if case .filling(let problem) = model.state { problem } else { nil }
        let busy = if case .filling = model.state { false } else { true }
        return SetupPages.createAccountPage(server: server, problem: problem, busy: busy, context: context)
    }

    /// Whether a stage page is shown.
    private var showsStage: Bool {
        model.stages.state != .idle
    }

    /// Keeps a field's text and redraws the page; typing into the user name or the password takes down the refusal that
    /// asked for it to be filled, as the sign-in page's do.
    private func edit(_ field: SetupFieldID, text: String) {
        if showsStage {
            stages.edit(field, text: text)
            show()
            return
        }
        context.values[field] = text
        switch field {
        case .userName: model.edited(.name)
        case .newPassword: model.edited(.password)
        default: break
        }
        show()
    }

    /// On a stage page, the stage's actions, Back ending the exchange; on the Create Account page, Continue registers with
    /// what was typed and Back and Cancel leave registration.
    package func perform(_ action: SetupAction) {
        if showsStage {
            if action == .back {
                model.cancel()
            } else {
                pageView.apply(stages.perform(action))
            }
            show()
            return
        }
        switch action {
        case .register:
            model.register(
                username: context.values[.userName] ?? "", password: context.values[.newPassword] ?? "", confirmation: context.values[.verifyPassword] ?? "")
        case .back, .cancel:
            leave()
        default:
            break
        }
    }
}
