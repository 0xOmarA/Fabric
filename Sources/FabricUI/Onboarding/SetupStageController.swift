package import AppKit
internal import FabricComponents
internal import FabricAPI
internal import FabricAccount
package import FabricPresentation

/// What a stage page knows besides the stage model's state, and what its controls do to the model (DESIGN 3.22.12):
/// what the fields hold, the region the phone number is dialled from, the last stage shown, and why the last attempt
/// was not sent. Continue over an empty password, token or address refuses that field and sends nothing; a number or
/// code the model refuses before sending stays with its sentence; an answer that was sent clears its field. The sign-in
/// window's registration and an operation's sheet both draw their stages through it.
@MainActor
final class SetupStageDriver {
    /// The stage model the pages answer.
    let model: UIAStageModel
    /// Where the pages are drawn.
    let form: SetupStageForm
    /// The fields' text and the region pop-up's country.
    private(set) var context: SetupContext
    /// Why the last attempt was not sent, until the next one or a new stage.
    private(set) var problem: SetupStageProblem?
    /// The stage shown last, which the page keeps, busy, while its answer is on its way.
    private(set) var shown: UIAStageRequest?
    /// Opens a policy in the default browser.
    private let open: (URL) -> Void

    /// A driver of `model` drawn as `form`, dialling numbers from `region` until the pop-up says otherwise.
    init(model: UIAStageModel, form: SetupStageForm, region: PhoneRegion?, open: @escaping (URL) -> Void) {
        self.model = model
        self.form = form
        self.open = open
        context = SetupContext(serverName: form.server?.name, region: region)
    }

    /// The page of `state`: the stage asked, or the last one, busy, while its answer is on its way; nothing when no
    /// stage was shown yet and the form has nothing to wait in (registration shows its own page then).
    func page(for state: UIAStageState) -> SetupPage? {
        switch state {
        case .asking(let request):
            note(request)
            return SetupStagePages.page(request, accepted: [], busy: false, form: form, problem: problem, context: context, flow: model.askingFlow)
        case .acceptingTerms(let terms):
            note(terms.request)
            return SetupStagePages.page(terms.request, accepted: terms.accepted, busy: false, form: form, problem: problem, context: context, flow: model.askingFlow)
        case .checking(let request):
            note(request)
            return SetupStagePages.page(request, accepted: [], busy: true, form: form, problem: nil, context: context, flow: model.askingFlow)
        case .unconfirmed(let request):
            note(request)
            return SetupStagePages.unconfirmedPage(request, form: form, context: context)
        case .idle:
            if let shown {
                return SetupStagePages.page(shown, accepted: [], busy: true, form: form, problem: nil, context: context, flow: model.askingFlow)
            }
            if case .sheet = form {
                return SetupStagePages.waitingPage(form: form)
            }
            return nil
        }
    }

    /// Keeps `request` as the stage shown; a new stage starts without the last one's problem.
    private func note(_ request: UIAStageRequest) {
        if request != shown {
            problem = nil
        }
        shown = request
    }

    /// Keeps what `field` holds; typing into a field Continue found empty takes its refusal down.
    func edit(_ field: SetupFieldID, text: String) {
        context.values[field] = text
        if problem == .unfilled(field) {
            problem = nil
        }
    }

    /// Carries out `action` on the stage model: the primary answers the stage, Back and Cancel end the exchange, a
    /// checkbox ticks its policy, Resend Code asks for another text, a policy's link opens it, and the region pop-up
    /// picks the country. Returns the fields whose text the answer cleared.
    @discardableResult
    func perform(_ action: SetupAction) -> [SetupFieldID: String] {
        switch action {
        case .submitStage:
            return submit()
        case .back, .cancel:
            model.cancel()
        case .tryAgain:
            model.keepChecking()
        case .resend:
            model.resendPhoneCode()
        case .toggleAgreement(let index):
            guard case .acceptingTerms(let terms) = model.state, terms.policies.indices.contains(index) else {
                break
            }
            let id = terms.policies[index].id
            model.setAccepted(id, !terms.accepted.contains(id))
        case .chooseRegion(let region):
            context.region = region
            if case .number(.countryNotTwoLetters)? = problem {
                problem = nil
            }
        case .learnMore(let address):
            if let url = URL(string: address), url.scheme == "https" || url.scheme == "http" {
                open(url)
            }
        default:
            break
        }
        return [:]
    }

    /// Answers the stage shown with what the page holds; an empty field, number or code is refused under its field and
    /// nothing is sent. An answer that was sent clears its field.
    ///
    /// The stage answered is the stage shown from here on, even when no page was worked out for it yet (the model asked
    /// after the window's last layout pass, and Continue came first): its refusal stays on the page drawn next, and the
    /// busy page while its answer is on its way is its own, never the stage before it.
    private func submit() -> [SetupFieldID: String] {
        guard let request = asked else {
            return [:]
        }
        note(request)
        problem = nil
        switch request.step {
        case .collectPassword:
            return send(.password) { model.submitPassword($0) }
        case .collectRegistrationToken:
            return send(.registrationToken) { model.submitRegistrationToken($0) }
        case .collectEmailAddress:
            return send(.emailAddress) { model.submitEmailAddress($0) }
        case .collectPhoneNumber:
            do throws(PhoneNumberError) {
                try model.submitPhoneNumber(country: context.region?.code ?? "", number: context.values[.phoneNumber] ?? "")
            } catch {
                problem = .number(error)
                return [:]
            }
            return cleared(.phoneNumber)
        case .awaitPhoneValidation(let pending):
            switch pending.code {
            case .submitURL:
                do throws(ValidationCodeError) {
                    try model.submitPhoneCode(context.values[.code] ?? "")
                } catch {
                    problem = .code(error)
                    return [:]
                }
                return cleared(.code)
            case .serverValidates:
                model.confirmPhone()
            }
        case .acceptTerms:
            model.acceptTerms()
        case .awaitEmailValidation:
            model.confirmEmail()
        case .completeInBrowser:
            switch request.browser {
            case .toOpen, .unconfirmed: model.openBrowserPage()
            case .opened: model.finishBrowserStep()
            }
        case .submitDummy, .submitTerms, .unsupported, .invalidParameters:
            model.cancel()
        }
        return [:]
    }

    /// The stage the model asks now.
    private var asked: UIAStageRequest? {
        switch model.state {
        case .asking(let request): request
        case .acceptingTerms(let terms): terms.request
        case .idle, .checking, .unconfirmed: nil
        }
    }

    /// Sends what `field` holds through `answer`, or refuses the empty field.
    private func send(_ field: SetupFieldID, _ answer: (String) -> Void) -> [SetupFieldID: String] {
        guard context.holdsText(field) else {
            problem = .unfilled(field)
            return [:]
        }
        answer(context.values[field] ?? "")
        return cleared(field)
    }

    /// Empties `field` after its answer was sent.
    private func cleared(_ field: SetupFieldID) -> [SetupFieldID: String] {
        context.values[field] = ""
        return [field: ""]
    }
}

/// The interactive-authentication sheet of an account operation (DESIGN 3.22.10, 3.22.12): each stage as a page of the
/// sign-in window's kinds (`SetupStagePages`), drawn by `SetupPageView` in the sheet layout (`SetupLayout.sheet`) in a
/// compact 420 pt sheet as tall as its page, so a password, terms, an address, a number, its code or a browser step look
/// like every other Settings sheet in light and dark: the 22 pt title and 13 pt body at the leading edge, Cancel and the
/// compact primary at the trailing edge (V1N-2: it was the sign-in page dropped into a sheet). Cancel ends the exchange,
/// and Escape presses it wherever the focus is. A change of the model's state
/// marks the view for layout, and the page is worked out again before the next layout pass.
///
/// ```swift
/// let sheet = SetupStageController(model: stages, server: "example.org", options: window.options)
/// ```
package final class SetupStageController: NSViewController {
    /// The width of a sheet that shows a sign-in page (Add Account, Sign In Again): Slack's sign-in column with 60 pt
    /// beside it.
    package static let width = SetupPageMetrics.authenticationSheetWidth
    /// A stage sheet's width: every compact Settings sheet's (V1N-2: the sign-in sheet's 520 pt made it a sign-in page).
    package static let sheetWidth = SheetShellSize.compact.width
    /// The stage model.
    package let model: UIAStageModel
    /// The page view.
    package let pageView: SetupPageView
    /// The pages' state and actions.
    private let driver: SetupStageDriver
    /// Whether the model changed since the page was worked out.
    private var isStale = false

    /// A sheet over `model` for an account of `server`, drawn with the window's display settings `options`, dialling
    /// numbers from `region` until the pop-up says otherwise and opening policies through `open`.
    package init(
        model: UIAStageModel, server: String?, options: DisplayOptionsSource, region: PhoneRegion? = PhoneRegion(.current),
        open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        self.model = model
        driver = SetupStageDriver(model: model, form: .sheet(server.map(SetupServer.init(name:))), region: region, open: open)
        pageView = SetupPageView(page: driver.page(for: model.state) ?? SetupStagePages.waitingPage(form: driver.form), appIcon: nil, options: options)
        super.init(nibName: nil, bundle: nil)
        pageView.onAction = { [weak self] action in
            self?.perform(action)
        }
        pageView.onEdit = { [weak self] field, text in
            self?.driver.edit(field, text: text)
            self?.show()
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
        SetupSheetSize.fit(pageView, width: Self.sheetWidth, in: self)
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

    /// Draws the page of the model's state and the driver's context; the page's title is the sheet window's title, for
    /// the Window menu and VoiceOver (DESIGN 3.22.1).
    private func show() {
        pageView.show(driver.page(for: model.state) ?? SetupStagePages.waitingPage(form: driver.form))
        title = pageView.page.title
    }

    /// Carries out `action` and draws the page it leaves.
    package func perform(_ action: SetupAction) {
        pageView.apply(driver.perform(action))
        show()
    }

    /// Escape, wherever the focus is in the sheet: the page's Cancel, while it can be pressed (DESIGN 3.22.10).
    override package func cancelOperation(_ sender: Any?) {
        guard let cancel = pageView.page.footer.leading, cancel.action == .cancel, cancel.isEnabled else {
            return
        }
        perform(.cancel)
    }
}

/// Sizes a sheet that shows a setup page: `width` wide and as tall as the page's column needs, so the sheet's window
/// opens at the page's height.
@MainActor
enum SetupSheetSize {
    /// Lays `page` out at `width` and makes it, and `controller`'s preferred size, as tall as its column needs.
    static func fit(_ page: SetupPageView, width: CGFloat, in controller: NSViewController) {
        let size = SetupPageHost.sheetSize(for: page, width: width, measuringAt: SetupPageView.contentSize.height) {
            page.neededHeight
        }
        page.preferredSize = size
        page.frame.size = size
        controller.preferredContentSize = size
    }
}
