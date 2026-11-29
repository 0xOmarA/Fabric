import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The sheets an account operation asks through (DESIGN 3.22.10) as the window shows them. An interactive-authentication
/// stage is drawn as a Settings sheet since V1N-2 (`expectSettingsSheet`: 420 pt wide, a 28 pt compact primary at the
/// trailing edge); Sign In Again stays a sign-in page (`expectSignInPageInTheSheet`). In detail: an interactive-authentication
/// stage (the password, refused once; the terms; a browser step) and Sign In Again (its methods, and a refused
/// password), light and dark, each the production sign-in page controller (`FormHosting.authenticationStage`,
/// `FormHosting.reauthentication`) in the production sheet window (`FormHosting.dialogWindow`). Each render is checked:
/// 520 pt wide and exactly as tall as the page asks (a window that also counted its title bar would be 28 pt taller), the
/// page's title, its sentence and the quiet Cancel at the foot drawn (read from the sidecar), Slack's 400 by 44 pt
/// aubergine primary, and nothing glass. The light password stage and Sign In Again are also written beside Slack's
/// sign-in page (`preferences/072`, a 1x capture cropped to the sheet's width around its 400 pt column and resampled to
/// 2x, top-aligned), so a point measures the same on both sides; a Mac without the capture gets the renders alone
/// (DESIGN.md 5.6). Slack has no dark capture of its sign-in page, so the dark renders stand alone.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AuthenticationDialogRenders {
    /// The stages, each as a Settings sheet (V1N-2): the password, the password the server refused, the terms and a
    /// browser step.
    @Test func authenticationStagesRenderAsSettingsSheets() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "authentication-dialogs")
        let page = try #require(URL(string: "https://example.org/_matrix/client/v3/auth/m.login.sso/fallback/web?session=s"))
        let terms = try Self.termsPolicies()
        let stages: [(state: String, request: UIAStageRequest, title: String, said: String)] = [
            (
                "confirm-password", UIAStageRequest(session: nil, step: .collectPassword(.user("noor")), previousAttempt: .none),
                SetupCopy.confirmPasswordTitle, AuthCopy.stage(UIAStageRequest(session: nil, step: .collectPassword(.user("noor")), previousAttempt: .none))
            ),
            (
                "confirm-password-refused", UIAStageRequest(session: nil, step: .collectPassword(.user("noor")), previousAttempt: .rejected(.forbidden)),
                SetupCopy.confirmPasswordTitle, SetupCopy.wrongPassword
            ),
            ("accept-terms", UIAStageRequest(session: nil, step: .acceptTerms(terms), previousAttempt: .none), SetupCopy.termsTitle, "Terms of Service"),
            (
                "continue-in-browser", UIAStageRequest(session: nil, step: .completeInBrowser(page, .fallback(.sso)), previousAttempt: .none),
                SetupCopy.browserStepTitle, AuthCopy.stage(UIAStageRequest(session: nil, step: .completeInBrowser(page, .fallback(.sso)), previousAttempt: .none))
            ),
        ]
        var written: [DialogSheetRender] = []

        // Act
        for entry in stages {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let activity = Activity.tracked()
                let model = UIAStageModel(time: ManualTimeSource().timeSource)
                let request = entry.request
                let asking: @MainActor () async -> Void = {
                    _ = await model.responder(for: .registration).respond(to: request)
                }
                activity.root("test.uiaExchange", operation: asking)
                await activity.quiescent()
                let controller = FormHosting.authenticationStage(model, server: "example.org", options: .fixed(.standard))
                let render = try Self.render(controller, state: entry.state, title: entry.title, said: entry.said, appearance: appearance, into: folder)
                written.append(render)
                render.close()
                model.cancel()
                await activity.quiescent()
            }
        }

        // Assert
        #expect(written.count == stages.count * 2)
        written.forEach(Self.expectSettingsSheet)
    }

    /// Sign In Again with the server's browser method and the password, and after the server refused the password. Its
    /// Cancel, pressed while no attempt runs, closes the sheet once.
    @Test func signInAgainRendersAsASignInPageInTheSheet() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "authentication-dialogs")
        let options = try SetupRenderPages.oauth(createsAccounts: false, deviceGrant: false, legacy: [LoginFlow(type: .password)])
        let states: [(state: String, refused: Bool, said: String)] = [
            ("sign-in-again", false, AuthCopy.reauthExplanation(for: "@noor:example.org")),
            ("sign-in-again-refused", true, SetupCopy.wrongPassword),
        ]
        var written: [DialogSheetRender] = []
        let closes = CloseCount()
        var closedOnce: Bool?

        // Act
        for entry in states {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let model = ReauthenticationModel(backend: RefusingReauthentication(), options: options)
                let controller = FormHosting.reauthentication(model, options: .fixed(.standard), account: "@noor:example.org") { closes.count += 1 }
                let page = try #require(controller as? SetupReauthenticationController)
                if entry.refused {
                    page.pageView.onEdit(.password, "wrong")
                    page.perform(.signInWithPassword)
                    await model.settled()
                }
                let render = try Self.render(controller, state: entry.state, title: AuthCopy.reauthTitle, said: entry.said, appearance: appearance, into: folder)
                written.append(render)
                if closedOnce == nil {
                    page.pageView.leadingButton?.performClick(nil)
                    closedOnce = closes.count == 1
                }
                render.close()
            }
        }

        // Assert
        #expect(closedOnce == true)
        #expect(closes.count == 1)
        #expect(written.count == states.count * 2)
        written.forEach(Self.expectSignInPageInTheSheet)
    }

    /// Both composed Add Account routes render their own Cancel and restore the conversation it covered.
    @Test(arguments: [false, true])
    func addAccountRendersThroughItsInitiatingWindow(fromSettings: Bool) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "authentication-dialogs")
        let route = fromSettings ? "settings" : "account-menu"

        // Act
        let run = try await DesignScene.run(seeding: AssembledWindowRenders.parts) { scene, corpus in
            let controller = try #require(scene.composition.window)
            let main = try #require(controller.window)
            let room = try #require(corpus.manifest.rooms[.designReview])
            await scene.show(room, in: corpus.session)
            let parent = fromSettings ? try await SettingsRenders.open(.notifications, in: scene) : main
            await scene.operate("scene.addAccountReview") {
                if fromSettings {
                    controller.processParts?.addAccountFromSettings()
                } else {
                    controller.addAccountFromMenu(nil)
                }
            }
            let form = try #require(controller.form)
            let signIn = try #require(scene.composition.signIn)
            let page = try #require(signIn.controller.form as? SetupFlowController)
            let onParent = form.sheetParent === parent && controller.session === corpus.session
            let size = DesignSize(width: Int(form.window.frame.width.rounded()), height: Int(form.window.frame.height.rounded()))
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s22-dialogs", state: "add-account-\(route)", appearance: appearance, size: size)
                outputs.append(try await scene.render(RenderRequest(key: key), of: form.window, into: folder))
            }
            await scene.operate("scene.cancelAddAccountReview") {
                page.cancelOperation(nil)
            }
            let restored = controller.form == nil && controller.session === corpus.session && corpus.session.shownRoom == room
            let key = try RenderKey(surface: "s22-dialogs", state: "add-account-\(route)-returned", appearance: .light)
            let returned = try await scene.render(RenderRequest(key: key), into: folder)
            return (outputs, onParent, restored, returned)
        }

        // Assert
        let (sheets, onParent, restored, returned) = run.value
        #expect(onParent && restored && sheets.count == 2)
        for sheet in sheets {
            #expect(RenderedText.buttons(titled: SetupCopy.cancelButton, in: sheet.sidecar).count == 1)
        }
        #expect(RenderedText.buttons(titled: SetupCopy.cancelButton, in: returned.sidecar).isEmpty)
    }

    /// A composed Sign In Again sheet holds the continuity wait, replacement explanation and unsupported methods.
    @Test func reauthenticationContinuityAndNoMethodRenderInTheHost() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "authentication-dialogs")
        let result = ReviewedContinuity()

        // Act
        let run = try await DesignScene.run(seeding: AssembledWindowRenders.parts) { scene, corpus in
            let window = try #require(scene.composition.window)
            let account = corpus.session.surface.account
            let methods = SetupRenderPages.legacy([LoginFlow(type: .password)])
            let model = ReauthenticationModel(backend: result, options: methods)
            window.reauthenticationPreparation = { _, _ in .ready(model) }
            await scene.operate("scene.presentContinuityReview") { window.presentReauthentication() }
            try await scene.settle("the reauthentication sheet") { window.form != nil }
            let sheet = try #require(window.form?.window)
            let page = try #require(sheet.contentViewController as? SetupReauthenticationController)
            await scene.operate("scene.startContinuityReview") {
                page.pageView.onEdit(.password, "fixture")
                page.perform(.signInWithPassword)
            }
            try await scene.settle("the continuity retry") { model.state == .checking(.retrying) }
            let retry = try await Self.authReviewFrame("continuity-retry", in: sheet, scene: scene, into: folder)
            await result.replaceDevice()
            try await scene.settle("the replaced device explanation") { model.state == .deviceReplaced }
            let replaced = try await Self.authReviewFrame("device-replaced", in: sheet, scene: scene, into: folder)
            await scene.operate("scene.acknowledgeReplacedDevice") { page.perform(.finish) }
            let noMethod = ReauthenticationModel(backend: result, options: SetupRenderPages.legacy([]))
            window.reauthenticationPreparation = { _, _ in .ready(noMethod) }
            await scene.operate("scene.showNoCredentialMethod") { window.presentReauthentication() }
            try await scene.settle("the reauthentication sheet without a method") { window.form != nil }
            let unsupported = try #require(window.form?.window)
            let noMethods = try await Self.authReviewFrame("reauthentication-no-method", in: unsupported, scene: scene, into: folder)
            await scene.operate("scene.closeNoCredentialMethod") { window.closeForm() }
            return (retry, replaced, noMethods, account.userId.rawValue)
        }

        // Assert
        let (retry, replaced, noMethods, account) = run.value
        #expect(RenderedText.contains(SetupCopy.finishingAgain("example.org"), in: retry.sidecar))
        #expect(RenderedText.contains(AuthCopy.reauthReplaced(for: account), in: replaced.sidecar))
        #expect(RenderedText.buttons(titled: SetupCopy.done, in: replaced.sidecar).count == 1)
        #expect(RenderedText.buttons(titled: SetupCopy.signIn, in: noMethods.sidecar).isEmpty)
        #expect(RenderedText.buttons(titled: SetupCopy.cancelButton, in: noMethods.sidecar).count == 1)
    }

    /// A late discovery answer cannot open the previous account's password sheet after a switch.
    @Test func switchingAccountsDuringAuthenticationDiscoveryRendersTheSelectedAccount() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "authentication-dialogs")
        let reply = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

        // Act
        let run = try await DesignScene.run(seeding: [.row(.cast)]) { scene, corpus in
            let window = try #require(scene.composition.window)
            let main = try #require(window.window)
            let first = corpus.session.surface.key
            try await scene.settle("another registered account") { window.signedInAccounts.contains { $0.key != first } }
            let second = try #require(window.signedInAccounts.first { $0.key != first })
            let outdated = ReauthenticationModel(backend: ReviewedContinuity(), options: SetupRenderPages.legacy([LoginFlow(type: .password)]))
            var discoveryWaiting = false
            window.reauthenticationPreparation = { _, _ in
                discoveryWaiting = true
                for await _ in reply.stream {
                    break
                }
                return .ready(outdated)
            }
            await scene.operate("scene.holdAuthenticationDiscovery") { window.presentReauthentication() }
            try await scene.settle("the first account's held discovery") { discoveryWaiting }
            let waiting = try await Self.authReviewFrame("reauthentication-before-account-switch", in: main, scene: scene, into: folder)
            let item = try #require(window.accountMenu().items.first { $0.representedObject as? String == second.key.rawValue })
            let action = try #require(item.action)
            await scene.operate("scene.switchDuringAuthentication") {
                _ = NSApplication.shared.sendAction(action, to: item.target, from: item)
            }
            try await scene.settle("the selected account after a switch") { window.shownAccount == second.key }
            reply.continuation.yield(())
            await scene.rest()
            let selected = try await Self.authReviewFrame("reauthentication-after-account-switch", in: main, scene: scene, into: folder)
            return (waiting, selected, window.form == nil, window.shownAccount == second.key)
        }

        // Assert
        let (waiting, selected, noForm, switched) = run.value
        #expect(noForm && switched)
        #expect(!RenderedText.contains(AuthCopy.reauthTitle, in: waiting.sidecar))
        #expect(!RenderedText.contains(AuthCopy.reauthTitle, in: selected.sidecar))
    }

    /// Captures an app-owned authentication or main window after the composition has settled.
    private static func authReviewFrame(_ state: String, in window: NSWindow, scene: DesignScene, into folder: RenderRunFolder) async throws -> RenderOutput {
        let size = DesignSize(width: Int(window.frame.width.rounded()), height: Int(window.frame.height.rounded()))
        let key = try RenderKey(surface: "s22-dialogs", state: state, appearance: .light, size: size)
        return try await scene.render(RenderRequest(key: key), of: window, into: folder)
    }

    /// The in-app stage shows Done, waits on the server, and offers Continue in Browser only after an unconfirmed answer.
    @Test func browserDoneAndReturnRenderWithoutOpeningAnExternalPage() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "authentication-dialogs")
        let clock = ManualTimeSource()
        let activity = clock.timeSource.activity
        let model = UIAStageModel(time: clock.timeSource)
        let url = try #require(URL(string: "https://example.org/auth/fallback"))
        let request = UIAStageRequest(
            session: nil, step: .completeInBrowser(url, .fallback(.sso)), previousAttempt: .none, browser: .opened)
        let responder = model.responder(for: .contacts)
        var opened = 0

        // Act
        let initial = activity.root("review.browserReturned") { await responder.respond(to: request) }
        await activity.quiescent()
        let page = SetupStageController(model: model, server: "example.org", options: .fixed(.standard)) { _ in opened += 1 }
        let returned = try Self.render(
            page, state: "browser-returned", title: SetupCopy.browserStepTitle, said: AuthCopy.stage(request),
            appearance: .light, into: folder)
        page.perform(.submitStage)
        let answer = await initial.value
        let checked = model.state
        let checkingKey = try RenderKey(surface: "s22-dialogs", state: "browser-return-checking", appearance: .light)
        let checking = try WindowRenderer.render(returned.window, RenderRequest(key: checkingKey), into: folder)
        returned.close()
        let followUp = request.with(browser: .unconfirmed)
        let next = activity.root("review.browserUnconfirmed") { await responder.respond(to: followUp) }
        await activity.quiescent()
        let retry = try Self.render(
            page, state: "browser-return-unconfirmed", title: SetupCopy.browserStepTitle, said: AuthCopy.stage(followUp),
            appearance: .dark, into: folder)
        retry.close()
        model.cancel()
        _ = await next.value

        // Assert
        #expect(opened == 0)
        #expect(answer == .browserFinished && checked == .checking(request))
        #expect(RenderedText.contains(SetupCopy.checkingCode, in: checking.sidecar))
        #expect(RenderedText.buttons(titled: AuthCopy.doneButton, in: returned.output.sidecar).count == 1)
        #expect(RenderedText.buttons(titled: AuthCopy.continueInBrowserButton, in: retry.output.sidecar).count == 1)
    }

    /// Renders `controller` in the sheet window the app begins (`FormHosting.dialogWindow`) in `appearance`, writes the
    /// side-by-side of the light password stage and Sign In Again, and reads what the checks need.
    private static func render(
        _ controller: NSViewController, state: String, title: String, said: String, appearance: FabricTestHarness.DesignAppearance,
        into folder: RenderRunFolder
    ) throws -> DialogSheetRender {
        let window = FormHosting.dialogWindow(controller)
        window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
        let pageView = try #require(controller.view as? SetupPageView)
        pageView.layoutSubtreeIfNeeded()
        let key = try RenderKey(surface: "s22-dialogs", state: state, appearance: appearance)
        let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
        if appearance == .light, state == "sign-in-again" {
            try sideBySide(output, state: state)
        }
        return DialogSheetRender(
            window: window, output: output, title: title, said: said, asked: controller.preferredContentSize, primary: pageView.trailingButton?.frame)
    }

    /// Expects `render` to draw a stage as a Settings sheet (V1N-2): the compact sheets' width and exactly the page's
    /// height, its title, sentence and Cancel, the 28 pt compact primary narrower than half the sheet, and no glass.
    private static func expectSettingsSheet(_ render: DialogSheetRender) {
        let sidecar = render.output.sidecar
        let name = render.output.png.lastPathComponent
        #expect(Double(sidecar.render.size.width) == Double(SetupStageController.sheetWidth), "\(name) is \(sidecar.render.size.width) pt wide")
        #expect(Double(sidecar.render.size.height) == Double(render.asked.height), "\(name) is \(sidecar.render.size.height) pt tall, its page asks \(render.asked.height)")
        #expect(!RenderedText.frames(of: render.title, in: sidecar).isEmpty, "\(name) does not draw its title")
        #expect(RenderedText.contains(render.said, in: sidecar), "\(render.said) not drawn in \(name)")
        #expect(RenderedText.contains(SetupCopy.cancelButton, in: sidecar), "\(name) draws no Cancel")
        #expect(render.primary.map { $0.height == 28 && $0.width < SetupStageController.sheetWidth / 2 } == true, "\(name) primary: \(String(describing: render.primary))")
        #expect(GlassAudit.findings(in: sidecar).isEmpty, "\(name)")
    }

    /// Expects `render` to draw its sign-in page in the sheet: 520 pt wide and exactly the page's height, its title,
    /// sentence and Cancel, the 400 by 44 pt primary, and no glass.
    private static func expectSignInPageInTheSheet(_ render: DialogSheetRender) {
        let sidecar = render.output.sidecar
        let name = render.output.png.lastPathComponent
        #expect(Double(sidecar.render.size.width) == Double(SetupStageController.width), "\(name) is \(sidecar.render.size.width) pt wide")
        #expect(Double(sidecar.render.size.height) == Double(render.asked.height), "\(name) is \(sidecar.render.size.height) pt tall, its page asks \(render.asked.height)")
        #expect(!RenderedText.frames(of: render.title, in: sidecar).isEmpty, "\(name) does not draw its title")
        #expect(RenderedText.contains(render.said, in: sidecar), "\(render.said) not drawn in \(name)")
        #expect(RenderedText.contains(SetupCopy.cancelButton, in: sidecar), "\(name) draws no Cancel")
        #expect(render.primary.map { $0.width == 400 && $0.height == 44 } == true, "\(name) primary: \(String(describing: render.primary))")
        #expect(GlassAudit.findings(in: sidecar).isEmpty, "\(name)")
    }

    /// Writes the side-by-side PNG of `output` beside Slack's sign-in page (`preferences/072`, 1x), cropped to the sheet's
    /// 520 pt around its 400 pt column and resampled to 2x, when the capture is on this Mac.
    private static func sideBySide(_ output: RenderOutput, state: String) throws {
        let capture = DesignPaths.mainCheckout(of: DesignRepository.root).appending(path: ".build/design-refs/slack/preferences/072-sign-in-email-entry-light.jpg")
        let target = output.png.deletingLastPathComponent().appending(path: "\(state).light.side-by-side.png")
        if FileManager.default.fileExists(atPath: capture.path(percentEncoded: false)) {
            try CroppedSideBySide.write(reference: capture, crop: CGRect(x: 153, y: 0, width: 520, height: 586), scale: 2, render: output.png, to: target)
        }
    }

    /// Two terms policies, a privacy policy and terms of service, in English.
    private static func termsPolicies() throws -> [TermsPolicy] {
        [
            try TermsPolicy(
                id: "privacy_policy", version: "1.2", translations: [try TermsTranslation(language: "en", name: "Privacy Policy", url: "https://example.org/privacy")]),
            try TermsPolicy(
                id: "terms_of_service", version: "2.0", translations: [try TermsTranslation(language: "en", name: "Terms of Service", url: "https://example.org/tos")]),
        ]
    }
}

/// One sheet's render, its window, and what its checks read.
@MainActor
private struct DialogSheetRender {
    /// The sheet window rendered, kept open until the test is done with its page.
    let window: NSWindow
    /// What the renderer wrote.
    let output: RenderOutput
    /// The page's title.
    let title: String
    /// A sentence the page must draw.
    let said: String
    /// The size the page asked its window for.
    let asked: CGSize
    /// The primary's frame in the column, when the page has one.
    let primary: CGRect?

    /// Closes the window, letting its page go.
    func close() {
        window.contentViewController = nil
        window.close()
    }
}

/// How many times a sheet's close ran.
@MainActor
private final class CloseCount {
    /// The closes so far.
    var count = 0
}


/// Holds the device check while the authentication window paints its retry state.
private actor ReviewedContinuity: ReauthenticationBackend {
    /// The eventual replacement answer.
    private let result = TrackedStream<ReauthOutcome>.makeStream(bufferingPolicy: .bufferingNewest(1))

    /// Records the continuity retry and waits for the fixture's account answer.
    func reauthenticate(with method: ReauthMethod, observer: any SignInFinishObserver) async throws(ReauthFailure) -> ReauthOutcome {
        await observer.finishing(.retrying)
        for await outcome in result.stream {
            return outcome
        }
        throw .signIn(.cancelled)
    }

    /// Tells the app to explain that the original device is gone.
    func replaceDevice() {
        result.continuation.yield(.deviceReplaced)
    }
}
