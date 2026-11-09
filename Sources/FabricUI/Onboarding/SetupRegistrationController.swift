package import AppKit

/// The setup window's Create Account page over the legacy registration form (DESIGN 3.22.6): the user name with the
/// server inside its trailing end, the new password pair with its help line or the refusal of what was typed, and the
/// footer's Back and Continue. While the server's UIA stages ask, the stage form takes the page's place; Back leaves
/// registration for the method page.
///
/// ```swift
/// let page = SetupRegistrationController(model: form, server: "example.org", appIcon: icon) { leaveRegistration() }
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
    /// The fields' text.
    private var context = SetupContext()
    /// The stage form while a stage asks.
    private var stageForm: NSViewController?
    /// Whether the model changed since the page was worked out.
    private var isStale = false
    /// The view holding the page or the stage form.
    private let container = NSView(frame: NSRect(origin: .zero, size: SetupPageView.contentSize))

    /// The page over `model` for the server named `server`, calling `leave` for Back.
    package init(model: RegistrationModel, server: String, appIcon: NSImage?, leave: @escaping () -> Void) {
        self.model = model
        self.server = SetupServer(name: server)
        self.leave = leave
        context.serverName = server
        pageView = SetupPageView(page: SetupPages.createAccountPage(server: SetupServer(name: server), problem: nil, busy: false, context: context), appIcon: appIcon)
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

    /// The container is the controller's view; the page fills it.
    override package func loadView() {
        pageView.autoresizingMask = [.width, .height]
        pageView.frame = container.bounds
        container.addSubview(pageView)
        view = container
        preferredContentSize = SetupPageView.contentSize
        refresh()
    }

    /// Works the page out again when the model changed.
    override package func viewWillLayout() {
        super.viewWillLayout()
        if isStale {
            refresh()
        }
    }

    /// The page, or the stage form while a stage asks, observed so the next change marks the view stale.
    private func refresh() {
        isStale = false
        let (state, stage) = withObservationTracking {
            (model.state, model.stages.state)
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.isStale = true
                self?.container.needsLayout = true
            }
        }
        if stage != .idle {
            showStageForm()
            return
        }
        hideStageForm()
        let problem: RegistrationProblem? = if case .filling(let problem) = state { problem } else { nil }
        let busy = if case .filling = state { false } else { true }
        pageView.show(SetupPages.createAccountPage(server: server, problem: problem, busy: busy, context: context))
    }

    /// Shows the stage form in the page's place.
    private func showStageForm() {
        guard stageForm == nil else {
            return
        }
        let form = FormHosting.authenticationStage(model.stages)
        addChild(form)
        form.view.frame = container.bounds
        form.view.autoresizingMask = [.width, .height]
        container.addSubview(form.view)
        pageView.isHidden = true
        stageForm = form
    }

    /// Puts the page back.
    private func hideStageForm() {
        guard let form = stageForm else {
            return
        }
        form.view.removeFromSuperview()
        form.removeFromParent()
        stageForm = nil
        pageView.isHidden = false
    }

    /// Keeps a field's text and redraws the page; typing into the user name or the password takes down the refusal that
    /// asked for it to be filled, as the sign-in page's do.
    private func edit(_ field: SetupFieldID, text: String) {
        context.values[field] = text
        switch field {
        case .userName: model.edited(.name)
        case .newPassword: model.edited(.password)
        default: break
        }
        refresh()
    }

    /// Continue registers with what was typed; Back and Cancel leave registration.
    package func perform(_ action: SetupAction) {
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
