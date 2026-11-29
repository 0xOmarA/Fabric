import AppKit
import FabricAPI
import FabricCore
import FabricPresentation
import FabricTestTime
import Testing

@testable import FabricAccount
@testable import FabricUI

/// The interactive-authentication stages and the re-authentication sheet as pages of the sign-in window (DESIGN 3.22.10,
/// 3.22.12), the busy pages' Slack primary and spinner (3.22.2), and the sentence-case titles of every sign-in and
/// first-run page: each drawn by `SetupPageView` on the page's card, never by stock SwiftUI over the window's field.
@MainActor
@Suite(.serialized)
struct SetupStagePagesTests {
    /// The server the pages name.
    static let server = SetupServer(name: "example.org")
    /// A registration token stage.
    static let token = UIAStageRequest(session: nil, step: .collectRegistrationToken, previousAttempt: .none)
    /// A password stage.
    static let password = UIAStageRequest(session: nil, step: .collectPassword(.user("noor")), previousAttempt: .none)

    /// Starts the exchange side as a tracked task of `activity`, asking `model` for `request` and keeping the answer;
    /// `activity.quiescent()` returns once the stage is shown.
    static func ask(_ model: UIAStageModel, _ request: UIAStageRequest, in activity: Activity) -> StageAnswer {
        let answer = StageAnswer()
        let asking: @MainActor () async -> Void = {
            answer.value = await model.responder(for: .registration).respond(to: request)
        }
        activity.root("test.setupStage", operation: asking)
        return answer
    }

    /// The kind of each part, in order.
    static func kinds(_ page: SetupPage) -> [String] {
        SetupPagesTests.kinds(page)
    }

    /// Every stage the server can ask is one of Slack's sign-in steps: the server's tile, a title, the body, its one
    /// control (a field, the region pop-up and the number, a checkbox per policy, or none), the aubergine Continue (or the
    /// browser step's Continue in Browser and Done) answering the stage, and Back at the foot during registration, Cancel
    /// on a sheet.
    @Test func everyStageIsASlackSignInStep() throws {
        // Arrange
        let policies = try AuthFixtures.termsPolicies()
        let validation = ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: try EndpointURL("https://example.org/submit"))
        let pending = PhoneValidation(number: try PhoneNumber(country: "GB", number: "+44 7700 900123"), session: validation, sendAttempt: 1)
        let fallback = try #require(URL(string: "https://example.org/fallback"))
        let steps: [(UIANextStep, String, [String], String?)] = [
            (.collectPassword(.user("noor")), SetupCopy.confirmPasswordTitle, ["field:password"], SetupCopy.continueButton),
            (.collectRegistrationToken, SetupCopy.registrationTokenTitle, ["field:registrationToken"], SetupCopy.continueButton),
            (.acceptTerms(policies), SetupCopy.termsTitle, ["agreement", "agreement"], SetupCopy.continueButton),
            (.collectEmailAddress, SetupCopy.addEmailTitle, ["field:emailAddress"], SetupCopy.continueButton),
            (.collectPhoneNumber, SetupCopy.addPhoneTitle, ["region", "field:phoneNumber"], SetupCopy.continueButton),
            (.awaitPhoneValidation(pending), SetupCopy.enterTheCode, ["field:code", "trailing:\(SetupCopy.resendCode)"], SetupCopy.continueButton),
            (.completeInBrowser(fallback, .fallback(.sso)), SetupCopy.browserStepTitle, [], AuthCopy.continueInBrowserButton),
        ]
        var context = SetupContext(serverName: "example.org")
        context.region = PhoneRegion(code: "GB")

        // Act
        let pages = steps.map { step in
            SetupStagePages.page(
                UIAStageRequest(session: nil, step: step.0, previousAttempt: .none), accepted: [], busy: false, form: .registration(Self.server),
                problem: nil, context: context)
        }
        let sheet = SetupStagePages.page(Self.password, accepted: [], busy: false, form: .sheet(Self.server), problem: nil, context: context)

        // Assert
        for (page, step) in zip(pages, steps) {
            #expect(page.header == .serverTile(Self.server), "\(step.1)")
            #expect(page.title == step.1)
            #expect(page.body != nil, "\(step.1) has no body")
            #expect(Self.kinds(page) == step.2, "\(step.1): \(Self.kinds(page))")
            #expect(page.footer.trailing?.title == step.3 && page.footer.trailing?.action == .submitStage, "\(step.1)")
            #expect(page.footer.leading?.action == .back, "\(step.1)")
        }
        #expect(sheet.footer.leading?.action == .cancel && sheet.footer.leading?.title == SetupCopy.cancelButton)
    }

    /// Each operation's password stage says whose password it asks for and what it is for, the account in bold, so a
    /// deactivation and a routine device change never look alike once the question that led there is hidden (C-174:
    /// every flow but Deactivate said "Enter your password to continue."); registration keeps its plain sentence.
    @Test func eachOperationsPasswordStageNamesItsAccountAndWhatItIsFor() {
        // Arrange
        let flows = StageFlow.allCases.filter { $0 != .registration }

        // Act
        let sentences = flows.map { AuthCopy.stage(Self.password, form: .sheet(Self.server), flow: $0) }
        let pages = flows.map { flow in
            SetupStagePages.page(Self.password, accepted: [], busy: false, form: .sheet(Self.server), problem: nil, context: SetupContext(serverName: "example.org"), flow: flow)
        }
        let registering = AuthCopy.stage(Self.password, form: .registration(Self.server), flow: .registration)

        // Assert
        #expect(Set(sentences).count == flows.count, "\(sentences)")
        #expect(sentences.allSatisfy { $0.contains("noor") }, "\(sentences)")
        #expect(pages.allSatisfy { if case .accountDetails = $0.body { true } else { false } }, "\(pages.map(\.body))")
        #expect(registering == "Enter your password to continue.")
    }

    /// A refused password stage says what the server said (fourth audit S-C2): only `M_FORBIDDEN` reads as a wrong
    /// password and shakes the field; too many tries, a deactivated, locked or suspended account and any other code each
    /// have their own sentence and leave the field still.
    @Test func aRefusedPasswordSaysTheServersReason() throws {
        // Arrange
        let kinds: [MatrixErrorKind] = [.forbidden, .limitExceeded(retryAfter: .notGiven), .userDeactivated, .userLocked, .userSuspended, .unknown]
        let context = SetupContext(serverName: "example.org")

        // Act
        let pages = kinds.map { kind in
            SetupStagePages.page(
                UIAStageRequest(session: nil, step: .collectPassword(.user("noor")), previousAttempt: .rejected(kind)), accepted: [], busy: false,
                form: .sheet(Self.server), problem: nil, context: context)
        }
        let said = pages.map { page in
            page.parts.compactMap { part -> String? in if case .notice(.refusal(let text)) = part { text } else { nil } }
        }

        // Assert
        #expect(
            said == [
                [SetupCopy.wrongPassword], [SetupCopy.tooManyPasswordTries], [SetupCopy.accountDeactivated], [SetupCopy.accountLocked],
                [SetupCopy.accountSuspended], [SetupCopy.passwordNotAccepted],
            ])
        #expect(pages.map(\.refusalShakes) == [true, false, false, false, false, false])
    }

    /// A browser step says what the browser is for (DESIGN 3.22.12): on an account operation's sheet single sign-on asks
    /// the person to confirm it is them (the owner's account has no password: this is his Remove, Deactivate and Reset
    /// Identity); during registration the same stage is a step for the server; the check that a person is there, an
    /// unknown stage and the account page's reset each say theirs; once the page is open, Done finishes.
    @Test func aBrowserStepSaysWhatTheBrowserIsFor() throws {
        // Arrange
        let fallback = try #require(URL(string: "https://example.org/fallback"))

        // Act
        let reauthenticating = Self.browserBody(.fallback(.sso), .sheet(Self.server), at: fallback)
        let registering = Self.browserBody(.fallback(.sso), .registration(Self.server), at: fallback)
        let captcha = Self.browserBody(.fallback(.recaptcha), .registration(Self.server), at: fallback)
        let unknown = Self.browserBody(.fallback(.unknown("org.example.custom")), .sheet(Self.server), at: fallback)
        let accountPage = Self.browserBody(.accountManagement, .sheet(Self.server), at: fallback)
        let open = Self.browserBody(.fallback(.sso), .sheet(Self.server), at: fallback, opened: true)

        // Assert
        #expect(reauthenticating == SetupBody.plain("Confirm it's you in your browser."))
        #expect(registering == SetupBody.plain("Complete this step for example.org in your browser."))
        #expect(captcha == SetupBody.plain("Complete the check in your browser."))
        #expect(unknown == SetupBody.plain("Complete this step for example.org in your browser."))
        #expect(accountPage == SetupBody.plain("To reset your identity, confirm the reset on example.org's account page."))
        #expect(open == SetupBody.plain("Finish in your browser, then click Done."))
        #expect(AuthCopy.stage(UIAStageRequest(session: nil, step: .completeInBrowser(fallback, .fallback(.sso)), previousAttempt: .none))
            == "Confirm it's you in your browser.")
    }

    /// Draws the instructions for a browser stage in the given form.
    private static func browserBody(_ stage: BrowserStage, _ form: SetupStageForm, at url: URL, opened: Bool = false) -> SetupBody? {
        let request = UIAStageRequest(
            session: nil, step: .completeInBrowser(url, stage), previousAttempt: .none, browser: opened ? .opened : .toOpen)
        let context = SetupContext(serverName: "example.org")
        return SetupStagePages.page(request, accepted: [], busy: false, form: form, problem: nil, context: context).body
    }

    /// The registration token stage of the sign-in window is the page view itself, shown on the page's white card, with
    /// every line of it readable there (k02: the stage was a stock SwiftUI form over the window's aubergine field, its
    /// near-black text at 1.3:1).
    @Test func registrationStageIsDrawnOnThePageInReadableInk() async throws {
        // Arrange
        let activity = Activity.tracked()
        let stages = UIAStageModel(time: ManualTimeSource().timeSource)
        let model = RegistrationModel(
            backend: ScriptedSignInBackend(ScriptedSignInBackend.Script()), accounts: ScriptedAccountCompletion(.success(SetupFlowControllerTests.account)),
            hosts: AuthFixtures.hosts, stages: stages, deviceName: nil)
        let controller = SetupRegistrationController(model: model, server: "example.org", appIcon: nil, options: .fixed(.standard)) {}
        let window = SetupFlowHarness.window(showing: controller.view)
        window.appearance = NSAppearance(named: .aqua)
        let answer = Self.ask(stages, Self.token, in: activity)
        await activity.quiescent()

        // Act
        controller.view.layoutSubtreeIfNeeded()
        let page = controller.pageView
        let card = FabricColor.resolved(.cardBackground, in: .light)
        let fill = page.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }.map { FabricColor.components(of: $0, in: .light) }
        let labels = page.column.subviews.compactMap { $0 as? SetupLabel }
        let contrasts = labels.map { label -> CGFloat in
            let ink = (try? AttributedString(label.attributedStringValue, including: \.appKit))?.runs.first?.appKit.foregroundColor
            return ink.map { FabricColor.components(of: $0, in: .light).contrast(with: card) } ?? 0
        }
        let shown = (title: page.page.title, field: page.field(.registrationToken) != nil, visible: !page.isHiddenOrHasHiddenAncestor)
        stages.cancel()
        await activity.quiescent()
        window.close()

        // Assert
        #expect(controller.view === page)
        #expect(shown.visible && shown.field && shown.title == SetupCopy.registrationTokenTitle, "\(shown)")
        #expect(fill.map { abs($0.red - card.red) < 0.01 && abs($0.green - card.green) < 0.01 && abs($0.blue - card.blue) < 0.01 } == true, "\(String(describing: fill))")
        #expect(!labels.isEmpty && contrasts.allSatisfy { $0 >= 4.5 }, "\(contrasts)")
        #expect(answer.value == .cancel)
    }

    /// The terms stage's Continue waits until every policy is ticked through its own checkbox, then answers the stage
    /// once; a policy's name opens it in the browser.
    @Test func termsContinueWaitsForEveryTick() async throws {
        // Arrange
        let activity = Activity.tracked()
        let stages = UIAStageModel(time: ManualTimeSource().timeSource)
        var opened: [URL] = []
        let controller = SetupStageController(model: stages, server: "example.org", options: .fixed(.standard), region: nil) { opened.append($0) }
        let window = SetupFlowHarness.window(showing: controller.view)
        let request = UIAStageRequest(session: nil, step: .acceptTerms(try AuthFixtures.termsPolicies()), previousAttempt: .none)
        let answer = Self.ask(stages, request, in: activity)
        await activity.quiescent()
        controller.view.layoutSubtreeIfNeeded()

        // Act
        let before = controller.pageView.page.footer.trailing?.isEnabled
        controller.perform(.toggleAgreement(0))
        let one = controller.pageView.page.footer.trailing?.isEnabled
        controller.perform(.submitStage)
        let early = answer.value
        controller.perform(.toggleAgreement(1))
        let both = controller.pageView.page.footer.trailing?.isEnabled
        let ticks = controller.pageView.page.parts.compactMap { part -> Bool? in if case .agreement(let row) = part { row.isAgreed } else { nil } }
        controller.perform(.learnMore("https://example.org/privacy-en"))
        controller.perform(.submitStage)
        await activity.quiescent()
        window.close()

        // Assert
        #expect(before == false && one == false && both == true)
        #expect(early == nil)
        #expect(ticks == [true, true])
        #expect(answer.value == .acceptedTerms)
        #expect(opened == [URL(string: "https://example.org/privacy-en")])
    }

    /// Continue over an empty password refuses the field under it and sends nothing; once typed, the password answers
    /// the stage and leaves the field empty, and the sheet waits on the same page with its primary spinning.
    @Test func emptyFieldIsRefusedAndTypedAnswerIsSent() async throws {
        // Arrange
        let activity = Activity.tracked()
        let stages = UIAStageModel(time: ManualTimeSource().timeSource)
        let controller = SetupStageController(model: stages, server: "example.org", options: .fixed(.standard), region: nil) { _ in }
        let window = SetupFlowHarness.window(showing: controller.view)
        let answer = Self.ask(stages, Self.password, in: activity)
        await activity.quiescent()
        controller.view.layoutSubtreeIfNeeded()

        // Act
        controller.perform(.submitStage)
        let refused = controller.pageView.page
        let unanswered = answer.value
        controller.pageView.onEdit(.password, "correct horse")
        let edited = controller.pageView.page
        controller.perform(.submitStage)
        await activity.quiescent()
        controller.view.layoutSubtreeIfNeeded()
        let waiting = controller.pageView.page
        window.close()

        // Assert
        #expect(refused.notice == .refusal(SetupCopy.enterPassword) && refused.refusedField == .password, "\(Self.kinds(refused))")
        #expect(unanswered == nil)
        #expect(edited.notice == nil)
        #expect(answer.value == .password(Passphrase("correct horse")))
        #expect(controller.pageView.field(.password)?.stringValue == "")
        #expect(waiting.title == SetupCopy.confirmPasswordTitle && waiting.isBusy && waiting.footer.trailing?.isRunning == true)
        #expect(controller.pageView.trailingButton?.activity == .running)
    }

    /// Continue on a stage the model asked after the sheet last worked out its page (the press came before the window's
    /// next layout pass) answers that stage as the one shown: an empty number is refused on the page drawn next, and an
    /// address sent on the next stage, asked the same way, waits on the address's busy page, never on the number's.
    @Test func continueBeforeTheStagesPageWasWorkedOutKeepsItsRefusalAndItsBusyPage() async throws {
        // Arrange
        let activity = Activity.tracked()
        let stages = UIAStageModel(time: ManualTimeSource().timeSource)
        let driver = SetupStageDriver(model: stages, form: .sheet(Self.server), region: PhoneRegion(code: "GB")) { _ in }
        let before = driver.page(for: stages.state)
        let phone = Self.ask(stages, UIAStageRequest(session: nil, step: .collectPhoneNumber, previousAttempt: .none), in: activity)
        await activity.quiescent()

        // Act
        driver.perform(.submitStage)
        let refused = driver.page(for: stages.state)
        let email = Self.ask(stages, UIAStageRequest(session: nil, step: .collectEmailAddress, previousAttempt: .none), in: activity)
        await activity.quiescent()
        driver.edit(.emailAddress, text: "noor@example.org")
        driver.perform(.submitStage)
        let sending = driver.page(for: stages.state)
        await activity.quiescent()

        // Assert
        #expect(before?.title == SetupCopy.confirmItsYouTitle)
        #expect(refused?.title == SetupCopy.addPhoneTitle && refused?.notice == .refusal(SetupCopy.enterPhone))
        #expect(phone.value == .cancel)
        #expect(sending?.title == SetupCopy.addEmailTitle && sending?.isBusy == true, "\(String(describing: sending?.title))")
        #expect(email.value == .emailAddress("noor@example.org"))
    }

    /// A password set through Accessibility (a password manager, Voice Control, the acceptance runner) reaches the page
    /// as an edit and answers the stage, as a typed one does; AppKit's own secure field kept such a value from its
    /// delegate, so the page refused the stage with "Enter your password".
    @Test func passwordSetThroughAccessibilityAnswersTheStage() async throws {
        // Arrange
        let activity = Activity.tracked()
        let stages = UIAStageModel(time: ManualTimeSource().timeSource)
        let controller = SetupStageController(model: stages, server: "example.org", options: .fixed(.standard), region: nil) { _ in }
        let window = SetupFlowHarness.window(showing: controller.view)
        let answer = Self.ask(stages, Self.password, in: activity)
        await activity.quiescent()
        controller.view.layoutSubtreeIfNeeded()
        let field = try #require(controller.pageView.field(.password))

        // Act
        field.setAccessibilityValue("correct horse")
        controller.perform(.submitStage)
        await activity.quiescent()
        let page = controller.pageView.page
        window.close()

        // Assert
        #expect(field is NSSecureTextField)
        #expect(page.refusedField == nil, "\(Self.kinds(page))")
        #expect(answer.value == .password(Passphrase("correct horse")))
    }

    /// A password stage of an operation in Settings is a Settings sheet, not a sign-in page dropped into one (V1N-2): no
    /// server tile, the compact sheets' 420 pt width, the title in the sheets' 22 pt at the leading edge, and Cancel and a
    /// 28 pt Continue on one row ending at the sheet's trailing inset, Continue last; registration keeps the sign-in page.
    @Test func aStageInASettingsSheetIsDrawnAsASettingsSheet() async throws {
        // Arrange
        let activity = Activity.tracked()
        let stages = UIAStageModel(time: ManualTimeSource().timeSource)
        let controller = SetupStageController(model: stages, server: "example.org", options: .fixed(.standard), region: nil) { _ in }
        let window = SetupFlowHarness.window(showing: controller.view)
        _ = Self.ask(stages, Self.password, in: activity)
        await activity.quiescent()
        controller.view.layoutSubtreeIfNeeded()
        let registration = SetupStagePages.page(
            Self.password, accepted: [], busy: false, form: .registration(Self.server), problem: nil, context: SetupContext(serverName: "example.org"))

        // Act
        let page = controller.pageView.page
        let width = controller.preferredContentSize.width
        let title = Self.labels(in: controller.pageView).first { $0.stringValue == SetupCopy.confirmPasswordTitle }
        let titleSize = try title.map { try AttributedString($0.attributedStringValue, including: \.appKit) }?.runs.first?.appKit.font?.pointSize
        let primary = try #require(controller.pageView.trailingButton)
        let cancel = try #require(controller.pageView.leadingButton)
        let primaryFrame = primary.convert(primary.bounds, to: controller.pageView)
        let cancelFrame = cancel.convert(cancel.bounds, to: controller.pageView)
        let pageWidth = controller.pageView.bounds.width
        window.close()

        // Assert
        #expect(page.layout == .sheet && page.header == .none)
        #expect(registration.layout == .centred && registration.header == .serverTile(Self.server))
        #expect(width == 420)
        #expect(titleSize == 22, "\(String(describing: titleSize))")
        #expect(primaryFrame.height == 28, "\(primaryFrame)")
        #expect(abs(primaryFrame.maxX - (pageWidth - 24)) <= 1, "\(primaryFrame) in \(pageWidth)")
        #expect(cancelFrame.maxX < primaryFrame.minX, "\(cancelFrame) before \(primaryFrame)")
    }

    /// Every label under `view`.
    static func labels(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { sub in (sub as? NSTextField).map { [$0] } ?? [] + labels(in: sub) }
    }

    /// A token set through Accessibility on a plain field that is not being edited (another control has the focus, or
    /// no display shows the window) reaches the page as an edit and answers the stage; AppKit's own field reported such
    /// a value only while it was being edited.
    @Test func tokenSetThroughAccessibilityOnAFieldNotBeingEditedAnswersTheStage() async throws {
        // Arrange
        let activity = Activity.tracked()
        let stages = UIAStageModel(time: ManualTimeSource().timeSource)
        let controller = SetupStageController(model: stages, server: "example.org", options: .fixed(.standard), region: nil) { _ in }
        let window = SetupFlowHarness.window(showing: controller.view)
        let answer = Self.ask(stages, Self.token, in: activity)
        await activity.quiescent()
        controller.view.layoutSubtreeIfNeeded()
        let field = try #require(controller.pageView.field(.registrationToken))
        window.makeFirstResponder(nil)

        // Act
        let edited = field.currentEditor() == nil
        field.setAccessibilityValue("token-123")
        controller.perform(.submitStage)
        await activity.quiescent()
        let page = controller.pageView.page
        window.close()

        // Assert
        #expect(edited)
        #expect(page.refusedField == nil, "\(Self.kinds(page))")
        #expect(answer.value == .registrationToken("token-123"))
    }

    /// The phone stage sends the number with the region the pop-up shows, and an empty number is refused without a
    /// text being asked for.
    @Test func phoneNumberGoesWithTheChosenRegion() async throws {
        // Arrange
        let activity = Activity.tracked()
        let stages = UIAStageModel(time: ManualTimeSource().timeSource)
        let controller = SetupStageController(model: stages, server: "example.org", options: .fixed(.standard), region: PhoneRegion(code: "US")) { _ in }
        let window = SetupFlowHarness.window(showing: controller.view)
        let answer = Self.ask(stages, UIAStageRequest(session: nil, step: .collectPhoneNumber, previousAttempt: .none), in: activity)
        await activity.quiescent()

        // Act
        controller.perform(.submitStage)
        let empty = controller.pageView.page.notice
        controller.perform(.chooseRegion(try #require(PhoneRegion(code: "GB"))))
        controller.pageView.onEdit(.phoneNumber, "07700 900123")
        controller.perform(.submitStage)
        await activity.quiescent()
        window.close()

        // Assert
        #expect(empty == .refusal(SetupCopy.enterPhone))
        #expect(answer.value == .phoneNumber(try PhoneNumber(country: "GB", number: "07700 900123")))
    }

    /// The re-authentication sheet is a sign-in page: the server's tile, "Sign in again", the browser button over the
    /// divider and the password with Sign In under it and Cancel at the foot; Sign In over an empty password refuses it
    /// and sends nothing, a typed one runs with the primary spinning, and a wrong password is refused under its field.
    @Test func reauthenticationIsASignInPage() async throws {
        // Arrange
        let backend = ScriptedReauthBackend { () async throws(ReauthFailure) -> ReauthOutcome in throw .signIn(.wrongCredentials) }
        let options = SignInOptions(try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: false, legacy: [LoginFlow(type: .password)]))
        let model = ReauthenticationModel(backend: backend, options: options)
        let controller = SetupReauthenticationController(model: model, options: .fixed(.standard), account: "@noor:example.org") {}
        let window = SetupFlowHarness.window(showing: controller.view)

        // Act
        let first = controller.pageView.page
        controller.perform(.signInWithPassword)
        let empty = controller.pageView.page
        let sentEmpty = backend.methods
        controller.pageView.onEdit(.password, "correct horse")
        controller.perform(.signInWithPassword)
        let working = controller.pageView.page
        await model.settled()
        controller.view.layoutSubtreeIfNeeded()
        let refused = controller.pageView.page
        window.close()

        // Assert
        #expect(first.header == .serverTile(Self.server) && first.title == AuthCopy.reauthTitle)
        #expect(Self.kinds(first) == ["method:\(SetupCopy.continueWith("example.org"))", "or", "field:password"], "\(Self.kinds(first))")
        #expect(first.footer.trailing?.title == SetupCopy.signIn && first.footer.leading?.action == .cancel)
        #expect(empty.notice == .refusal(SetupCopy.enterPassword) && sentEmpty.isEmpty)
        #expect(working.isBusy && working.footer.trailing?.isRunning == true && working.footer.leading?.action == .cancel)
        #expect(backend.methods == [.password(Passphrase("correct horse"))])
        #expect(refused.notice == .refusal(SetupCopy.wrongPassword) && refused.refusedField == .password, "\(Self.kinds(refused))")
    }

    /// Sends Escape's `cancelOperation:` to `controller`, as it reaches the sheet's controller up the responder chain with
    /// the focus anywhere in the sheet; nothing happens when the controller does not answer it.
    static func pressEscape(on controller: NSViewController) {
        _ = controller.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
    }

    /// Cancel never leaves the re-authentication sheet holding the window (DESIGN 3.22.10): every methods page has it at
    /// the foot, a server's that offers no method too; it closes the sheet, Escape (`cancelOperation:`, which reaches the
    /// controller from wherever the focus is) presses it, and while an attempt runs it stops the attempt and leaves the
    /// sheet up.
    @Test func reauthenticationCancelClosesTheSheetOrStopsTheAttempt() async throws {
        // Arrange
        let backend = ScriptedReauthBackend { () async throws(ReauthFailure) -> ReauthOutcome in throw .signIn(.wrongCredentials) }
        let model = ReauthenticationModel(backend: backend, options: SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .password)])))
        var closes = 0
        let controller = SetupReauthenticationController(model: model, options: .fixed(.standard), account: "@noor:example.org") { closes += 1 }
        let window = SetupFlowHarness.window(showing: controller.view)
        let none = SignInOptions(AuthFixtures.legacyProfile([]))
        let bare = SetupReauthPages.page(.choosing(nil), options: none, server: Self.server, context: SetupContext(serverName: "example.org"), attempt: nil, closes: true, account: "@noor:example.org")

        // Act
        controller.pageView.onEdit(.password, "correct horse")
        controller.perform(.signInWithPassword)
        controller.perform(.cancel)
        let stopped = (state: model.state, closes: closes)
        controller.perform(.cancel)
        Self.pressEscape(on: controller)
        await model.settled()
        window.close()

        // Assert
        #expect(bare.footer.leading?.action == .cancel && bare.footer.leading?.isEnabled == true, "\(Self.kinds(bare))")
        #expect(stopped.state == .choosing(nil) && stopped.closes == 0, "\(stopped)")
        #expect(closes == 2)
    }

    /// Escape on the stage sheet (`cancelOperation:`, which reaches the controller from wherever the focus is) presses its
    /// Cancel, which ends the exchange.
    @Test func escapeOnTheStageSheetPressesCancel() async throws {
        // Arrange
        let activity = Activity.tracked()
        let stages = UIAStageModel(time: ManualTimeSource().timeSource)
        let controller = SetupStageController(model: stages, server: "example.org", options: .fixed(.standard), region: nil) { _ in }
        let window = SetupFlowHarness.window(showing: controller.view)
        let answer = Self.ask(stages, Self.password, in: activity)
        await activity.quiescent()

        // Act
        Self.pressEscape(on: controller)
        await activity.quiescent()
        let answered = answer.value
        stages.cancel()
        await activity.quiescent()
        window.close()

        // Assert
        #expect(answered == .cancel)
    }

    /// A page busy with its own request keeps Slack's aubergine primary with Slack's spinner in place of its title, and
    /// the status line under the field gives up its own spinner; a page busy with a browser method holds its primary
    /// aubergine and spins in the status line; no busy page draws AppKit's spoked wheel (j04).
    @Test func busyPagesKeepSlacksPrimaryAndItsSpinner() throws {
        // Arrange
        let options = SignInOptions(try AuthFixtures.oauthProfile(createsAccounts: true, deviceGrant: true, legacy: [LoginFlow(type: .password)]))
        var typed = SetupPagesTests.named
        typed.values = [.account: "noor", .password: "correct horse"]
        let pages = [
            ("signing in", SetupPages.page(for: .working(options, .password), context: typed)),
            ("looking up", SetupPages.page(for: .discovering, context: SetupPagesTests.named)),
            ("browser", SetupPages.page(for: .working(options, .oauth(.signIn)), context: typed)),
            ("setting up", SetupPages.page(for: .working(options, .creatingAccount), context: typed)),
        ]
        let aubergine = FabricColor.resolved(.signInPrimary, in: .light)

        // Act
        let drawn = pages.map { name, page -> (String, SetupPrimaryButton.Activity?, SRGBValue?, Int, Int) in
            let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
            view.appearance = NSAppearance(named: .aqua)
            view.layoutSubtreeIfNeeded()
            let primary = view.trailingButton
            let fill = primary?.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }.map { FabricColor.components(of: $0, in: .light) }
            let all = Self.descendants(of: view)
            return (name, primary?.activity, fill, all.filter { $0 is SetupSpinner }.count, all.filter { $0 is NSProgressIndicator }.count)
        }

        // Assert
        let byName = Dictionary(uniqueKeysWithValues: drawn.map { ($0.0, $0) })
        #expect(byName["signing in"]?.1 == .running && byName["looking up"]?.1 == .running && byName["browser"]?.1 == .held)
        for (name, activity, fill, _, _) in drawn where activity != nil {
            #expect(fill.map { abs($0.red - aubergine.red) < 0.01 && abs($0.green - aubergine.green) < 0.01 && abs($0.blue - aubergine.blue) < 0.01 } == true, "\(name): \(String(describing: fill))")
        }
        #expect(byName["signing in"]?.3 == 1 && byName["looking up"]?.3 == 1, "one spinner, in the primary")
        #expect(byName["browser"]?.3 == 1 && byName["setting up"]?.3 == 1)
        #expect(drawn.allSatisfy { $0.4 == 0 }, "\(drawn.map { ($0.0, $0.4) })")
    }

    /// Every title of the sign-in and first-run pages, the stages' and the re-authentication sheet's included, is in
    /// sentence case as Slack's are ("Sign in to your workspace", "What's your name?"): no word after the first starts
    /// with a capital unless it is a name (Matrix, Mac, a server), and so is Forgot password? (j03).
    @Test func pageTitlesAreSentenceCase() throws {
        // Arrange
        let titles = [
            SetupCopy.signInTitle, SetupCopy.signInTo("example.org"), SetupCopy.createAccountTitle, SetupCopy.resetTitle, SetupCopy.checkEmail,
            SetupCopy.newPasswordTitle, SetupCopy.enterTheCode, SetupCopy.guestTitle, SetupCopy.signInCodeTitle, SetupCopy.deviceGrantTitle,
            SetupCopy.settingUp, SetupCopy.keepSafeTitle, SetupCopy.notifyTitle, SetupCopy.verifyTitle, SetupCopy.doneTitle, SetupCopy.confirmPasswordTitle,
            SetupCopy.registrationTokenTitle, SetupCopy.termsTitle, SetupCopy.addEmailTitle, SetupCopy.addPhoneTitle, SetupCopy.checkMessagesTitle,
            SetupCopy.browserStepTitle, SetupCopy.confirmItsYouTitle, AuthCopy.reauthTitle, SetupCopy.forgotPassword,
        ]
        let names: Set<String> = ["Matrix", "Mac", "example.org"]

        // Act
        let capitalised = titles.filter { title in
            title.split(separator: " ").dropFirst().contains { word in
                !names.contains(String(word)) && word.first?.isUppercase == true
            }
        }

        // Assert
        #expect(capitalised.isEmpty, "\(capitalised)")
    }

    /// Every view under `root`, `root` included.
    static func descendants(of root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(descendants)
    }
}

/// The exchange side of a stage: the answer the page gave it, once it gave one.
@MainActor
final class StageAnswer {
    /// The answer, absent while the exchange waits.
    var value: UIAAnswer?
}
