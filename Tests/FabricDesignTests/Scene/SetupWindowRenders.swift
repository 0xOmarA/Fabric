import AppKit
import FabricAPI
import FabricAppRole
import FabricNotify
@testable import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The setup window (DESIGN.md 3.22, 3.23; [S22], [S23]) rendered light and dark at its 1280 × 800 pt content size:
/// step 1 and its notices, the method page for each kind of server, the sign-in code, guest, Create Account and device
/// grant pages, "Setting up your account…", and every first-run page. Each page is the production `SetupPages` or
/// `FirstRunPlan` value of a sign-in state, drawn by the production `SetupWindowController`; the renders are checked for
/// the window's geometry, for glass, and for `inputError` only on refusals of input.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SetupWindowRenders {
    /// The setup window's size: the main window's default, where the app shows the page.
    static let size = DesignSize(width: 1280, height: 800)

    /// Every sign-in page renders light and dark at the window's size, with the column inside the space between the
    /// title bar and the footer, no glass in the window, and `inputError` drawn only on the pages that refuse input.
    @Test func everySignInStateRenders() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "setup")
        let pages = try SetupRenderPages.signIn()

        // Act
        let outputs = try Self.render(pages, surface: "s22", values: SetupRenderPages.typed, into: folder)
        _ = try DesignAudits.write(outputs.map(\.output), surface: "s22-setup", context: .other, into: folder)

        // Assert
        #expect(outputs.count == pages.count * 2)
        for (state, page, output) in outputs.map({ ($0.state, $0.page, $0.output) }) {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            #expect(GlassAudit.findings(in: output.sidecar).isEmpty, "\(state)")
            #expect(output.sidecar.render.size == Self.size, "\(state)")
            #expect(Self.drawsInputError(output.sidecar) == page.marksInputError, "\(state)")
            if state == "reset-text-link" || state == "reset-offer-withdrawn" {
                #expect(RenderedText.contains(page.title, in: output.sidecar))
                #expect(RenderedText.buttons(titled: SetupCopy.backButton, in: output.sidecar).count == 1)
                let buttons = RenderedText.buttons(titled: SetupCopy.continueButton, in: output.sidecar)
                #expect(buttons.count == (state == "reset-text-link" ? 1 : 0))
                #expect(page.fields.isEmpty)
            }
        }
    }

    /// The registration stages as pages of the sign-in window (3.22.12), light and dark at the window's size, each one of
    /// Slack's sign-in steps on the page's card with its title, field and aubergine Continue; and the re-authentication
    /// and stage sheets (3.22.10) in their sheet windows at the sizes their pages ask for. No glass anywhere, and
    /// `inputError` only on the pages that refuse what was typed.
    @Test func stagePagesAndSheetsRender() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "setup")
        let pages = try SetupRenderPages.stages()

        // Act
        let outputs = try Self.render(pages, surface: "s22", values: SetupRenderPages.typed, into: folder)
        let sheets = try await SetupSheetRenders.render(into: folder)
        _ = try DesignAudits.write(outputs.map(\.output) + sheets.map(\.output), surface: "s22-stages", context: .other, into: folder)

        // Assert
        #expect(outputs.count == pages.count * 2)
        for (state, page, output) in outputs.map({ ($0.state, $0.page, $0.output) }) {
            #expect(GlassAudit.findings(in: output.sidecar).isEmpty, "\(state)")
            #expect(!RenderedText.frames(of: page.title, in: output.sidecar).isEmpty, "\(state) does not draw its title")
            #expect(Self.drawsInputError(output.sidecar) == page.marksInputError, "\(state)")
        }
        #expect(sheets.count == SetupSheetRenders.states.count * 2)
        for (state, title, output) in sheets.map({ ($0.state, $0.title, $0.output) }) {
            #expect(GlassAudit.findings(in: output.sidecar).isEmpty, "\(state)")
            #expect(!RenderedText.frames(of: title, in: output.sidecar).isEmpty, "\(state) does not draw its title")
        }
    }

    /// The method pages and step 1 in the main window at its least size, 760 × 480 pt: the 400 pt column keeps its
    /// width, the page scrolls under the title bar, and nothing in it is glass.
    @Test func smallestWindowPagesRender() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "setup")
        let pages = try SetupRenderPages.smallestWindow()
        let size = DesignSize(width: 760, height: 480)

        // Act
        let rendered = try Self.render(pages, surface: "s22", values: SetupRenderPages.typed, size: size, into: folder)

        // Assert
        #expect(rendered.count == pages.count * 2)
        for output in rendered.map(\.output) {
            #expect(output.sidecar.render.size == size)
            #expect(GlassAudit.findings(in: output.sidecar).isEmpty)
        }
    }

    /// A rejected legacy code restores the original native button title in the minimum-size window.
    @Test func refusedLegacyCodeRestoresThePaintedContinueLabel() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "setup")
        let size = DesignSize(width: 760, height: 480)
        let options = SetupRenderPages.legacy([LoginFlow(type: .token, getLoginToken: true)])
        var context = SetupContext(serverName: "example.org", values: [.signInCode: "ABCD-EFGH"])
        context.route = .signInCode
        let entered = SetupPages.page(for: .choosing(options, nil), context: context)
        let submitting = SetupPages.page(for: .working(options, .signInCode), context: context)
        let refused = SetupPages.page(for: .choosing(options, .signInCodeRejected), context: context)

        // Act
        var outputs: [(ready: RenderOutput, retried: RenderOutput)] = []
        for appearance in RenderSet.a.appearances {
            let controller = SetupWindowController(page: entered, appIcon: nil, options: .fixed(.standard))
            let window = try #require(controller.window)
            defer { window.close() }
            controller.pageView.apply(context.values)
            let initialKey = try RenderKey(surface: "s22", state: "sign-in-code-ready-small", appearance: appearance, size: size)
            let ready = try WindowRenderer.render(window, RenderRequest(key: initialKey), into: folder)
            controller.pageView.show(submitting)
            controller.pageView.layoutSubtreeIfNeeded()
            controller.pageView.show(refused)
            let key = try RenderKey(surface: "s22", state: "sign-in-code-retry-small", appearance: appearance, size: size)
            outputs.append((ready, try WindowRenderer.render(window, RenderRequest(key: key), into: folder)))
        }

        // Assert
        #expect(outputs.count == 2)
        for (ready, retried) in outputs {
            let initial = try #require(RenderedText.buttons(titled: SetupCopy.continueButton, in: ready.sidecar).first)
            let button = try #require(RenderedText.buttons(titled: SetupCopy.continueButton, in: retried.sidecar).first)
            #expect(button == initial && button.width == 400 && button.height == 44)
            let centre = DesignRect(x: button.x + 150, y: button.y + 8, width: 100, height: 28)
            #expect(InkMeasure.colours(in: centre, of: retried.pixels) > 2)
            #expect(Self.drawsInputError(retried.sidecar))
        }
    }

    /// The actual first-run host stays mounted during the simulated system question and reveals the account on Done.
    @Test func firstRunNotificationAndWindowHandoffRender() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "setup")
        let presenter = HeldFirstRunPermission()
        let keyResult = HeldFirstRunRecovery()
        let size = DesignSize(width: 760, height: 480)

        // Act
        let run = try await DesignScene.run(presenter: .held(presenter)) { scene in
            let session = try await scene.signIn(keepingFirstRun: true)
            let window = try #require(scene.composition.window)
            let original = try #require(window.window)
            let container = SignInContainer()
            let account = session.surface.account
            let reader = FirstRunReviewReader(pool: session.surface.readers)
            await scene.operate("scene.presentFirstRunReview") {
                window.firstRun?.finished()
                let device = OwnDevice(user: account.userId, device: account.deviceId, account: account.key)
                let security = SecurityModel(
                    device: device, reader: reader, feed: session.surface.feed, scheduler: window.scheduler, time: scene.time.timeSource)
                let actions = SecurityActionModel(
                    account: account.key, gateway: keyResult, stages: UIAStageModel(time: scene.time.timeSource), time: scene.time.timeSource)
                window.showForm(container)
                _ = window.show(session: session, keepingSignIn: container)
                let coordinator = FirstRunCoordinator(
                    window: window, session: session, inline: container, securityModel: security, actionModel: actions)
                window.firstRun = coordinator
                coordinator.start()
            }
            try await scene.settle("the independent first run") { window.firstRun?.controller != nil }
            let firstRun = try #require(window.firstRun?.controller)
            let readFailure = try RenderKey(surface: "s23", state: "security-overview-failed-short", appearance: .light, size: size)
            let securityError = try await scene.render(RenderRequest(key: readFailure), into: folder)
            await reader.permitReads()
            await scene.operate("scene.retryFirstRunSecurity") {
                firstRun.perform(.tryAgain)
            }
            try await scene.settle("the supported recovery setup") { firstRun.step == .keepSafe }
            await scene.operate("scene.makeFixtureRecoveryKey") {
                firstRun.perform(.makeRecoveryKey)
            }
            try await scene.settle("the shown recovery key") { firstRun.holdsRecoveryKey }
            await scene.operate("scene.confirmFixtureRecoveryKey") {
                firstRun.pageView.field(.lastGroup)?.stringValue = HeldFirstRunRecovery.lastGroup
                firstRun.pageView.onEdit(.lastGroup, HeldFirstRunRecovery.lastGroup)
                firstRun.perform(.keyWasSaved)
            }
            let confirming = try RenderKey(surface: "s23", state: "saved-key-confirming", appearance: .light, size: Self.size)
            let keyPending = try await scene.render(RenderRequest(key: confirming), into: folder)
            await keyResult.refuse()
            try await scene.settle("the refused saved-key confirmation") { firstRun.stage == .page && firstRun.page.notice != nil }
            let failed = try RenderKey(surface: "s23", state: "saved-key-refused", appearance: .dark, size: Self.size)
            let keyError = try await scene.render(RenderRequest(key: failed), into: folder)
            await scene.operate("scene.continueFirstRunWithoutRecovery") {
                firstRun.perform(.skipStep)
                firstRun.perform(.turnOnNotifications)
                firstRun.securityOverviewFailed()
            }
            let waitingKey = try RenderKey(surface: "s23", state: "notification-prompt-short", appearance: .light, size: size)
            let waiting = try await scene.render(RenderRequest(key: waitingKey), into: folder)
            await presenter.decline()
            try await scene.settle("the separate background step") { firstRun.step == .loginItems }
            let nextKey = try RenderKey(surface: "s23", state: "notification-answered-short", appearance: .dark, size: size)
            let answer = try await scene.render(RenderRequest(key: nextKey), into: folder)
            let corpus = DesignCorpus(scene: scene, session: session)
            let room = try await corpus.createRoom(by: .ava, ["name": "First Run Review", "invite": [.string(CorpusPerson.noor.userID)]])
            try await corpus.noorAccepts(room, named: false)
            await scene.operate("scene.finishFirstRunReview") {
                firstRun.perform(.skipStep)
                firstRun.perform(.finish)
            }
            let sameWindow = window.window === original && window.session === session && window.signInPage == nil
            let finalKey = try RenderKey(surface: "s23", state: "account-after-first-run-short", appearance: .light, size: size)
            let final = try await scene.render(RenderRequest(key: finalKey), into: folder)
            return (securityError, keyPending, keyError, waiting, answer, final, sameWindow)
        }

        // Assert
        let (securityError, keyPending, keyError, waiting, answer, final, sameWindow) = run.value
        #expect(sameWindow)
        #expect(RenderedText.contains("Security setup", in: securityError.sidecar))
        #expect(RenderedText.contains(SetupCopy.firstRunSecurityReadFailed, in: securityError.sidecar))
        #expect(RenderedText.buttons(titled: SetupCopy.tryAgain, in: securityError.sidecar).count == 1)
        #expect(RenderedText.contains(SetupCopy.recordingSavedKey, in: keyPending.sidecar))
        #expect(RenderedText.contains(SecurityCopy.result(.failed(.internalFault)), in: keyError.sidecar))
        #expect(RenderedText.buttons(titled: SetupCopy.continueButton, in: keyError.sidecar).count == 1)
        #expect(RenderedText.contains(SetupCopy.awaitingNotificationPermission, in: waiting.sidecar))
        #expect(RenderedText.contains("Security setup", in: waiting.sidecar))
        #expect(RenderedText.contains(SetupCopy.firstRunSecurityReadFailed, in: waiting.sidecar))
        #expect(RenderedText.buttons(titled: SetupCopy.tryAgain, in: waiting.sidecar).isEmpty)
        #expect(RenderedText.contains(SetupCopy.loginItemsTitle, in: answer.sidecar))
        #expect(RenderedText.contains(SetupCopy.notificationPermissionDeclined, in: answer.sidecar))
        #expect(RenderedText.contains("First Run Review", in: final.sidecar))
        #expect(!RenderedText.contains(SetupCopy.doneTitle, in: final.sidecar))
    }

    /// Every first-run page renders light and dark as Slack's onboarding step: the kicker over the numbered pages.
    @Test func everyFirstRunPageRenders() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "setup")
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: false)
        let pages = plan.steps.map { step in
            (Self.name(of: step), plan.page(step, recoveryKey: "EsTj 3yST y93F SLpB jJsz eAXc 2XzA ygD3 w69H fGaN TKBj jXEd"))
        }

        // Act
        let outputs = try Self.render(pages, surface: "s23", into: folder)
        _ = try DesignAudits.write(outputs.map(\.output), surface: "s23-first-run", context: .other, into: folder)

        // Assert
        #expect(outputs.count == plan.steps.count * 2)
        for output in outputs.map(\.output) {
            #expect(GlassAudit.findings(in: output.sidecar).isEmpty)
            #expect(!Self.drawsInputError(output.sidecar))
        }
    }

    /// The two system handoffs in the last numbered step draw distinct primary labels.
    @Test func permissionActionsSayWhatMacOSWillAsk() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "setup")
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false)
        let pages = [
            ("first-run-notify", plan.page(.notify)),
            ("first-run-login-items", plan.page(.loginItems)),
        ]

        // Act
        let outputs = try Self.render(pages, surface: "s23", into: folder)

        // Assert
        #expect(outputs.count == 4)
        for render in outputs {
            let background = render.state == "first-run-login-items"
            let title = background ? "Allow Background Activity" : "Turn On Notifications"
            let other = background ? "Turn On Notifications" : "Allow Background Activity"
            let action: SetupAction = background ? .allowBackgroundItem : .turnOnNotifications
            #expect(!RenderedText.frames(of: title, in: render.output.sidecar).isEmpty, "\(render.state)")
            #expect(RenderedText.frames(of: other, in: render.output.sidecar).isEmpty, "\(render.state)")
            #expect(!RenderedText.frames(of: "Not Now", in: render.output.sidecar).isEmpty, "\(render.state)")
            #expect(render.page.kicker == (background ? "Step 3 of 3" : "Step 2 of 3"))
            #expect(render.page.footer.trailing?.action == action)
        }
    }

    /// The live first-run controller's skip, recovery offer, wait and retry states in both review appearances.
    @Test func firstRunTransitionsRender() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "setup")
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: false)
        let skip = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))
        let recovery = FirstRunController(plan: plan, appIcon: nil, options: .fixed(.standard))

        // Act
        skip.perform(.skipStep)
        recovery.thisMacVerified()
        let offer = recovery.page
        recovery.perform(.makeRecoveryKey)
        let making = recovery.page
        recovery.setUpWaitsForKeys(true)
        let waiting = recovery.page
        recovery.recoveryKeyFailed("The server could not finish setup.")
        let failure = recovery.page
        let pages = [
            ("notify-after-skip", skip.page), ("recovery-offer", offer), ("recovery-making", making),
            ("recovery-waiting-for-keys", waiting), ("recovery-failed", failure),
        ]
        let outputs = try Self.render(pages, surface: "s23", into: folder)

        // Assert
        #expect(outputs.count == 10)
        for (state, page) in pages {
            let renders = outputs.filter { $0.state == state }.map(\.output)
            #expect(renders.map(\.sidecar.render.appearance) == [.light, .dark])
            for render in renders {
                #expect(!RenderedText.frames(of: page.title, in: render.sidecar).isEmpty)
                #expect(!Self.drawsInputError(render.sidecar))
            }
        }
        #expect(skip.page.kicker == "Step 2 of 3")
        #expect(making.notice?.sentence != waiting.notice?.sentence)
        #expect(failure.footer.trailing?.title == SetupCopy.tryAgain)
    }

    /// The wrong password's shake (3.22.12, 3.22.13), recorded by `MotionRecorder` as the method page turns into its
    /// refusal: without Reduce Motion the password's box gains its `position` swing and nothing else moves; under Reduce
    /// Motion the page gains no motion at all, which `MotionAudit` passes. A second refusal of the same sentence (the page
    /// drawn again unchanged) does not shake again.
    @Test func wrongPasswordShakesOnlyWithoutReduceMotion() throws {
        // Arrange
        let options = SetupRenderPages.legacy([LoginFlow(type: .password)])
        let typed = SetupContext(serverName: "example.org", values: [.server: "example.org", .account: "noor", .password: "secret"])
        let before = SetupPages.page(for: .choosing(options, nil), context: typed)
        let refused = SetupPages.page(for: .choosing(options, .wrongCredentials), context: typed)
        let key = try RenderKey(surface: "s22", state: "methods-wrong-password", appearance: .light, size: Self.size)

        // Act
        var logs: [MotionSetting: (log: MotionLog, again: MotionStep, passwordShakes: Bool)] = [:]
        for motion in [MotionSetting.standard, .reduced] {
            let window = FixtureWindows.make(size: Self.size)
            let page = SetupPageView(page: before, appIcon: nil, options: .fixed(DisplayOptions(motion: motion)))
            window.contentView = page
            page.layoutSubtreeIfNeeded()
            let step = MotionRecorder.record(step: "wrong password", kind: .moving, expected: ["position"], under: page) {
                page.show(refused)
                page.layoutSubtreeIfNeeded()
            }
            let again = MotionRecorder.record(step: "drawn again", kind: .moving, expected: [], under: page) {
                page.needsLayout = true
                page.layoutSubtreeIfNeeded()
            }
            let box = page.box(of: .password)
            logs[motion] = (MotionLog(render: key, steps: [step]), again, box?.layer?.animation(forKey: SetupPageView.shakeKey) != nil)
            window.close()
        }

        // Assert
        let moving = try #require(logs[.standard])
        let reduced = try #require(logs[.reduced])
        #expect(moving.passwordShakes)
        #expect(!reduced.passwordShakes)
        #expect(moving.log.steps[0].animations.map(\.keyPath) == ["position"], "\(moving.log.steps[0].animations)")
        #expect(moving.log.steps[0].animations.allSatisfy { $0.layer.hasPrefix("FabricUI.SetupFieldBox") && $0.key == SetupPageView.shakeKey })
        #expect(MotionAudit.findings(in: moving.log, reduceMotion: .off).isEmpty)
        #expect(moving.again.animations.isEmpty, "\(moving.again.animations)")
        #expect(reduced.log.steps[0].animations.isEmpty, "\(reduced.log.steps[0].animations)")
        #expect(MotionAudit.findings(in: reduced.log, reduceMotion: .on).isEmpty)
    }

    /// A sign-in step that gives way to the next (the server page to the method page) shows the new page in one frame,
    /// every part final: no fade, no slide, with or without Reduce Motion (DECISIONS.md, Motion 1-3).
    @Test func aPageChangeHasNoMotion() throws {
        // Arrange
        let options = SetupRenderPages.legacy([LoginFlow(type: .password)])
        let typed = SetupContext(serverName: "example.org", values: [.server: "example.org", .account: "noor"])
        let server = SetupPages.page(for: .askingServer(nil), context: typed)
        let methods = SetupPages.page(for: .choosing(options, nil), context: typed)
        var steps: [MotionStep] = []

        // Act
        for motion in [MotionSetting.standard, .reduced] {
            let window = FixtureWindows.make(size: Self.size)
            let page = SetupPageView(page: server, appIcon: nil, options: .fixed(DisplayOptions(motion: motion)))
            window.contentView = page
            page.layoutSubtreeIfNeeded()
            steps.append(MotionRecorder.record(step: "next page", kind: .moving, expected: [], under: page) {
                page.show(methods)
                page.layoutSubtreeIfNeeded()
            })
            window.close()
        }

        // Assert
        #expect(server.title != methods.title)
        #expect(steps.allSatisfy { $0.animations.isEmpty }, "\(steps.map(\.animations))")
    }

    /// The render state's name of a first-run page.
    static func name(of step: FirstRunStep) -> String {
        switch step {
        case .verify: "first-run-verify"
        case .keepSafe: "first-run-keep-safe"
        case .notify: "first-run-notify"
        case .loginItems: "first-run-login-items"
        case .done: "first-run-done"
        }
    }

    /// Renders each page light and dark in a production setup window of `size`, its fields holding `values`.
    static func render(
        _ pages: [(String, SetupPage)], surface: String, values: [String: [SetupFieldID: String]] = [:], size: DesignSize = Self.size, into folder: RenderRunFolder
    ) throws -> [SetupRender] {
        var outputs: [SetupRender] = []
        for (state, page) in pages {
            for appearance in RenderSet.a.appearances {
                let output = try autoreleasepool {
                    let icon = SetupRenderPages.appIcon(dark: appearance == .dark)
                    let controller = SetupWindowController(page: page, appIcon: icon, options: .fixed(.standard))
                    controller.pageView.apply(values[state] ?? [:])
                    let window = try #require(controller.window)
                    defer { window.close() }
                    let key = try RenderKey(surface: surface, state: state, appearance: appearance, size: size)
                    return try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                }
                outputs.append(SetupRender(state: state, page: page, output: output))
            }
        }
        return outputs
    }

    /// Whether any text of a render is drawn in `inputError`.
    static func drawsInputError(_ sidecar: RenderSidecar) -> Bool {
        let error = [FabricUI.DesignAppearance.light, .dark].map { FabricColor.resolved(.inputError, in: $0) }
        return sidecar.views.contains { view in
            view.textRuns.contains { run in
                if run.colourRole?.contains("inputError") == true {
                    return true
                }
                guard let colour = run.ink.declared else {
                    return false
                }
                return error.contains { abs(Double($0.red) - colour.red) < 0.01 && abs(Double($0.green) - colour.green) < 0.01 && abs(Double($0.blue) - colour.blue) < 0.01 }
            }
        }
    }
}

/// One render of the setup window.
struct SetupRender {
    /// The state's name.
    let state: String
    /// The page drawn.
    let page: SetupPage
    /// What the renderer wrote.
    let output: RenderOutput
}

/// The setup window's pages for the renders, each worked out by `SetupPages` from a sign-in state over a fixture server.
enum SetupRenderPages {
    /// The homeserver of the renders.
    static let homeserver = try! HomeserverURL(validating: "https://example.org")
    /// Versions the fixture servers speak.
    static let versions = SupportedVersions(versions: ["v1.1", "v1.11"])

    /// The app icon's flat export for the appearance (DESIGN.md 3.22.3).
    @MainActor
    static func appIcon(dark: Bool) -> NSImage? {
        NSImage(contentsOf: DesignRepository.root.appending(path: dark ? "Packaging/AppIcon-Dark-1024.png" : "Packaging/AppIcon-1024.png"))
    }

    /// A legacy server's methods.
    static func legacy(_ flows: [LoginFlow], guest: Bool = false) -> SignInOptions {
        let versions = guest ? SupportedVersions(versions: ["v1.1", "v1.2", "v1.11"]) : versions
        return SignInOptions(HomeserverProfile(baseURL: homeserver, identityServer: .none, versions: versions, auth: .legacy(LoginFlows(flows: flows))))
    }

    /// A server with OAuth metadata and these legacy flows beside it.
    static func oauth(createsAccounts: Bool, deviceGrant: Bool, legacy: [LoginFlow]) throws -> SignInOptions {
        let metadata = AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"), registrationEndpoint: try EndpointURL("https://auth.example.org/register"),
            deviceAuthorizationEndpoint: deviceGrant ? try EndpointURL("https://auth.example.org/device") : nil,
            promptValuesSupported: createsAccounts ? ["create"] : nil)
        let flows: LegacyFlowsAvailability = legacy.isEmpty ? .none : .flows(LoginFlows(flows: legacy))
        return SignInOptions(HomeserverProfile(baseURL: homeserver, identityServer: .none, versions: versions, auth: .oauth(metadata, legacy: flows)))
    }

    /// The `m.login.sso` flow of an OAuth 2.0 aware server.
    static let preferringOAuth = LoginFlow(type: .sso, extensions: JSONObject(members: [JSONObject.Member(key: "oauth_aware_preferred", value: .bool(true))]))

    /// What the fields hold in the renders, by state name.
    static let typed: [String: [SetupFieldID: String]] = [
        "stage-token-refused": [.registrationToken: "lantern-invite"],
        "stage-phone": [.phoneNumber: "07700 900123"],
        "methods-password": [.account: "noor", .password: "correct horse"],
        "methods-wrong-password": [.account: "noor", .password: "correct horse"],
        "methods-signing-in": [.account: "noor", .password: "correct horse"],
        "methods-try-again": [.account: "noor", .password: "correct horse"],
        "methods-matrix-id": [.password: "correct horse"],
        "step1-looking-up": [.server: "example.org"],
        "step1-confirm": [.server: "example.org"],
        "step1-no-server": [.server: "example.org"],
        "sign-in-code-refused": [.signInCode: "8F3K-2QLM"],
        "create-account-weak": [.userName: "noor", .newPassword: "password", .verifyPassword: "password"],
        "reset-not-found": [.resetContact: "noor@example.org"],
        "reset-wrong-code": [.code: "391 044"],
        "reset-new-password": [.newPassword: "Lantern-41!", .verifyPassword: "Lantern-14!"],
        "reset-open-link-first": [.newPassword: "Lantern-41!", .verifyPassword: "Lantern-41!"],
        "reset-phone": [.resetContact: "07700 900123"],
        "smallest-window-methods": [.account: "07700 900123", .password: "correct horse"],
        "smallest-window-step1": [.server: "example.org"],
    ]

    /// The pages the smallest window's renders draw: the method page with a number typed and the region pop-up under it,
    /// an OAuth server's method page under a long name with the device grant, and step 1's callout.
    static func smallestWindow() throws -> [(String, SetupPage)] {
        let longName = SetupContext(serverName: "matrix.example.org", values: [.server: "matrix.example.org"])
        let oauth = try oauth(createsAccounts: true, deviceGrant: true, legacy: [LoginFlow(type: .password)])
        var context = SetupContext(serverName: "example.org", values: [.server: "example.org", .account: "07700 900123", .password: "x"])
        context.region = PhoneRegion(code: "GB")
        let password = legacy([LoginFlow(type: .password), LoginFlow(type: .token, getLoginToken: true)], guest: true)
            .applying(registration: .offered(RegistrationOffer(flows: [])), gaveUp: false)
        return [
            ("smallest-window-methods", SetupPages.page(for: .choosing(password, nil), context: context)),
            ("smallest-window-oauth", SetupPages.page(for: .choosing(oauth, nil), context: longName)),
            ("smallest-window-step1", SetupPages.page(for: .confirmingServer(.wellKnownUnavailable(.serverUnavailable(status: 503))), context: context)),
        ]
    }

    /// Every sign-in page the renders draw, by state name.
    static func signIn() throws -> [(String, SetupPage)] {
        let named = SetupContext(serverName: "example.org", values: [.server: "example.org"])
        let password = legacy([LoginFlow(type: .password), LoginFlow(type: .token, getLoginToken: true)], guest: true)
            .applying(registration: .offered(RegistrationOffer(flows: [])), gaveUp: false)
        let github = try MxcUri("mxc://example.org/github")
        let gitlab = try MxcUri("mxc://example.org/gitlab")
        let providers = legacy([
            LoginFlow(type: .password),
            LoginFlow(
                type: .sso,
                identityProviders: [
                    IdentityProvider(id: "github", name: UserText("GitHub"), icon: github), IdentityProvider(id: "gitlab", name: UserText("GitLab"), icon: gitlab),
                ]),
        ]).applying(registration: .notOffered, gaveUp: false)
            .applying(picture: ProviderPictures.picture(.github), of: github).applying(picture: ProviderPictures.picture(.gitlab), of: gitlab)
        let both = try oauth(createsAccounts: true, deviceGrant: true, legacy: [LoginFlow(type: .password)])
        let preferred = try oauth(createsAccounts: true, deviceGrant: true, legacy: [preferringOAuth])
        let waiting = legacy([LoginFlow(type: .password)])
        let gaveUp = legacy([LoginFlow(type: .password)])
            .applying(registration: .temporary(.unavailable), gaveUp: true)
        let grant = DeviceGrantPrompt(
            DeviceAuthorizationResponse(
                deviceCode: DeviceCode("device"), userCode: "482913", verificationURI: "https://auth.example.org/device",
                verificationURIComplete: "https://auth.example.org/device?code=482913", expiresIn: 600))
        guard let shortfall = PasswordShortfall([.digit, .symbol]) else {
            throw SetupRenderFailure.noShortfall
        }
        var typed = named
        typed.values[.account] = "noor"
        typed.values[.password] = "secret"
        var user = named
        user.enteredUser = "@noor:example.org"
        var retrying = typed
        retrying.retry = .signInWithPassword
        var code = named
        code.route = .signInCode
        var guest = named
        guest.route = .guest
        let server = SetupServer(name: "example.org")
        return [
            ("step1", SetupPages.page(for: .askingServer(nil), context: SetupContext())),
            ("step1-looking-up", SetupPages.page(for: .discovering, context: named)),
            ("step1-confirm", SetupPages.page(for: .confirmingServer(.wellKnownUnavailable(.serverUnavailable(status: 503))), context: named)),
            ("step1-no-server", SetupPages.page(for: .askingServer(.discovery(.versionsUnreachable(.serverUnavailable(status: 502)))), context: named)),
            ("methods-password", SetupPages.page(for: .choosing(password, nil), context: typed)),
            ("methods-providers", SetupPages.page(for: .choosing(providers, nil), context: named)),
            ("methods-both-apis", SetupPages.page(for: .choosing(both, nil), context: named)),
            ("methods-oauth-preferred", SetupPages.page(for: .choosing(preferred, nil), context: named)),
            ("methods-matrix-id", SetupPages.page(for: .choosing(password, nil), context: user)),
            ("methods-wrong-password", SetupPages.page(for: .choosing(providers, .wrongCredentials), context: typed)),
            ("methods-probes-waiting", SetupPages.page(for: .choosing(waiting, nil), context: named)),
            ("methods-probes-gave-up", SetupPages.page(for: .choosing(gaveUp, nil), context: named)),
            ("methods-signing-in", SetupPages.page(for: .working(password, .password), context: typed)),
            ("methods-try-again", SetupPages.page(for: .choosing(password, .connection(.serverUnavailable)), context: retrying)),
            ("methods-browser", SetupPages.page(for: .working(both, .oauth(.signIn)), context: named)),
            ("sign-in-code", SetupPages.page(for: .choosing(password, nil), context: code)),
            ("sign-in-code-refused", SetupPages.page(for: .choosing(password, .signInCodeRejected), context: code)),
            ("guest", SetupPages.page(for: .choosing(password, nil), context: guest)),
            ("guest-refused", SetupPages.page(for: .choosing(password, .methodNotOffered), context: guest)),
            ("create-account", SetupPages.createAccountPage(server: server, problem: nil, busy: false, context: named)),
            ("create-account-weak", SetupPages.createAccountPage(server: server, problem: .passwordWeak(shortfall), busy: false, context: named)),
            ("device-grant", SetupPages.page(for: .showingDeviceGrant(both, grant), context: named)),
            ("setting-up", SetupPages.page(for: .working(both, .creatingAccount), context: named)),
        ] + (try reset(named)) + (try unofferedAndLinkReset())
    }

    /// The registration stages as the sign-in window's pages (3.22.12): the token, the token refused, the terms with one
    /// policy ticked, the email address and its link, the phone number with the region pop-up, the texted code refused,
    /// a browser step and the password, and the token's answer on its way.
    static func stages() throws -> [(String, SetupPage)] {
        let server = SetupServer(name: "example.org")
        var context = SetupContext(serverName: "example.org")
        context.region = PhoneRegion(code: "GB")
        let policies = try [
            TermsPolicy(
                id: "privacy_policy", version: "1.2", translations: [try TermsTranslation(language: "en", name: "Privacy Policy", url: "https://example.org/privacy")]),
            TermsPolicy(
                id: "terms_of_service", version: "2.0",
                translations: [try TermsTranslation(language: "en", name: "Terms of Service", url: "https://example.org/terms")]),
        ]
        let validation = ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: try EndpointURL("https://example.org/submit"))
        let pending = PhoneValidation(number: try PhoneNumber(country: "GB", number: "+44 7700 900123"), session: validation, sendAttempt: 1)
        let email = ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: nil)
        guard let fallback = URL(string: "https://example.org/_matrix/client/v3/auth/m.login.sso/fallback/web?session=s") else {
            throw SetupRenderFailure.noURL
        }
        func page(_ name: String, _ step: UIANextStep, rejected: Bool = false, accepted: Set<String> = [], busy: Bool = false) -> (String, SetupPage) {
            let request = UIAStageRequest(session: nil, step: step, previousAttempt: rejected ? .rejected(.forbidden) : .none)
            return (name, SetupStagePages.page(request, accepted: accepted, busy: busy, form: .registration(server), problem: nil, context: context))
        }
        return [
            page("stage-token", .collectRegistrationToken),
            page("stage-token-refused", .collectRegistrationToken, rejected: true),
            page("stage-terms", .acceptTerms(policies), accepted: ["privacy_policy"]),
            page("stage-email", .collectEmailAddress),
            page("stage-check-email", .awaitEmailValidation(email)),
            page("stage-phone", .collectPhoneNumber),
            (
                "stage-phone-code-refused",
                SetupStagePages.page(
                    UIAStageRequest(session: nil, step: .awaitPhoneValidation(pending), previousAttempt: .rejected(.threepidAuthFailed)), accepted: [],
                    busy: false, form: .registration(server), problem: nil, context: context)
            ),
            page("stage-browser", .completeInBrowser(fallback, .fallback(.sso))),
            page("stage-password", .collectPassword(.user("noor"))),
            page("stage-token-sending", .collectRegistrationToken, busy: true),
        ]
    }

    /// The text-message link without an input and the terminal fallback after an offer was withdrawn.
    static func unofferedAndLinkReset() throws -> [(String, SetupPage)] {
        let server = SetupServer(name: "example.org")
        let phone = try PhoneNumber(country: "GB", number: "07700900123")
        let hosts = ValidationHosts(homeserver: homeserver, identityServer: nil, issuer: nil)
        let link = PasswordResetSession(
            contact: .phone(phone), validation: ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: nil), hosts: hosts, interactiveSession: nil)
        var terminal = SetupContext(serverName: server.name)
        terminal.withdrawnResetServer = server.name
        return [
            ("reset-text-link", SetupResetPages.page(.followingLink(link, nil), media: .phone, server: server, context: SetupContext(), mismatch: false)),
            ("reset-offer-withdrawn", SetupResetPages.page(.askingContact(.notOffered), media: .email, server: server, context: terminal, mismatch: false)),
        ]
    }

    /// Forgot Password?'s pages: each medium's first page and a refusal, the email's link, the texted code with a wrong
    /// code, the new password with a mismatch, and the changed page.
    static func reset(_ named: SetupContext) throws -> [(String, SetupPage)] {
        let server = SetupServer(name: "example.org")
        let hosts = ValidationHosts(homeserver: homeserver, identityServer: nil, issuer: nil)
        let email = PasswordResetSession(
            contact: .email("noor@example.org"), validation: ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: nil), hosts: hosts,
            interactiveSession: nil)
        let phone = PasswordResetSession(
            contact: .phone(try PhoneNumber(country: "GB", number: "+44 7700 900123")),
            validation: ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: try EndpointURL("https://example.org/submit")), hosts: hosts,
            interactiveSession: nil)
        var typed = named
        typed.values[.resetContact] = "noor@example.org"
        var differing = named
        differing.values[.newPassword] = "Lantern-41!"
        differing.values[.verifyPassword] = "Lantern-14!"
        var matching = named
        matching.values[.newPassword] = "Lantern-41!"
        matching.values[.verifyPassword] = "Lantern-41!"
        var phoneTyped = named
        phoneTyped.region = PhoneRegion(code: "GB")
        phoneTyped.values[.resetContact] = "07700 900123"
        return [
            ("reset-email", SetupResetPages.page(.askingContact(nil), media: .email, server: server, context: named, mismatch: false)),
            ("reset-either-refused", SetupResetPages.page(.askingContact(.contactEmpty), media: .emailAndPhone, server: server, context: named, mismatch: false)),
            ("reset-phone", SetupResetPages.page(.askingContact(nil), media: .phone, server: server, context: phoneTyped, mismatch: false)),
            ("reset-not-found", SetupResetPages.page(.askingContact(.contactNotFound), media: .email, server: server, context: typed, mismatch: false)),
            ("reset-check-email", SetupResetPages.page(.followingLink(email, nil), media: .email, server: server, context: named, mismatch: false)),
            ("reset-wrong-code", SetupResetPages.page(.enteringCode(phone, .wrongCode), media: .phone, server: server, context: named, mismatch: false)),
            ("reset-new-password", SetupResetPages.page(.choosingPassword(email, nil), media: .email, server: server, context: differing, mismatch: true)),
            ("reset-open-link-first", SetupResetPages.page(.choosingPassword(email, .followTheLinkFirst), media: .email, server: server, context: matching, mismatch: false)),
            ("reset-changed", SetupResetPages.page(.changed, media: .email, server: server, context: named, mismatch: false)),
        ]
    }
}

/// Why the setup window's pages could not be built.
enum SetupRenderFailure: Error {
    /// The fixture password met every requirement.
    case noShortfall
    /// A fixture address did not parse.
    case noURL
}

/// One render of a sheet.
struct SheetRender {
    /// The state's name.
    let state: String
    /// The title the sheet's page draws.
    let title: String
    /// What the renderer wrote.
    let output: RenderOutput
}

/// The re-authentication and stage sheets (DESIGN 3.22.10) in the sheet window the window that asked begins them in
/// (`FormHosting.dialogWindow`), each at the size its page asks for: the re-authentication sheet offering OAuth and the
/// password, the same after a wrong password, and an account operation's password stage.
@MainActor
enum SetupSheetRenders {
    /// The states rendered.
    static let states = ["reauth", "reauth-wrong-password", "uia-sheet-password"]

    /// Renders each sheet light and dark into `folder`.
    static func render(into folder: RenderRunFolder) async throws -> [SheetRender] {
        let options = SignInOptions(
            HomeserverProfile(
                baseURL: SetupRenderPages.homeserver, identityServer: .none, versions: SetupRenderPages.versions,
                auth: .oauth(
                    AuthServerMetadata(
                        issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
                        tokenEndpoint: try EndpointURL("https://auth.example.org/token"), registrationEndpoint: nil, deviceAuthorizationEndpoint: nil,
                        promptValuesSupported: nil),
                    legacy: .flows(LoginFlows(flows: [LoginFlow(type: .password)])))))
        var outputs: [SheetRender] = []
        let reauth = ReauthenticationModel(backend: RefusingReauthentication(), options: options)
        outputs += try render(SetupReauthenticationController(model: reauth, options: .fixed(.standard), account: "@noor:example.org"), state: "reauth", title: AuthCopy.reauthTitle, into: folder)
        let refused = ReauthenticationModel(backend: RefusingReauthentication(), options: options)
        let refusedSheet = SetupReauthenticationController(model: refused, options: .fixed(.standard), account: "@noor:example.org")
        refusedSheet.pageView.onEdit(.password, "correct horse")
        refusedSheet.perform(.signInWithPassword)
        await refused.settled()
        outputs += try render(refusedSheet, state: "reauth-wrong-password", title: AuthCopy.reauthTitle, into: folder)
        let activity = Activity.tracked()
        let stages = UIAStageModel(time: ManualTimeSource().timeSource)
        let asking: @MainActor () async -> Void = {
            _ = await stages.responder(for: .registration).respond(to: UIAStageRequest(session: nil, step: .collectPassword(.user("noor")), previousAttempt: .none))
        }
        activity.root("design.uiaSheet", operation: asking)
        await activity.quiescent()
        outputs += try render(SetupStageController(model: stages, server: "example.org", options: .fixed(.standard), region: nil) { _ in }, state: "uia-sheet-password", title: SetupCopy.confirmPasswordTitle, into: folder)
        stages.cancel()
        await activity.quiescent()
        return outputs
    }

    /// Renders `controller`'s window, at the size its page asks for, light and dark.
    private static func render(_ controller: NSViewController, state: String, title: String, into folder: RenderRunFolder) throws -> [SheetRender] {
        var outputs: [SheetRender] = []
        for appearance in RenderSet.a.appearances {
            let window = FormHosting.dialogWindow(controller)
            let size = DesignSize(width: Int(window.frame.width.rounded()), height: Int(window.frame.height.rounded()))
            let key = try RenderKey(surface: "s22", state: state, appearance: appearance, size: size)
            outputs.append(SheetRender(state: state, title: title, output: try WindowRenderer.render(window, RenderRequest(key: key), into: folder)))
            window.contentViewController = nil
            window.close()
        }
        return outputs
    }
}

/// A re-authentication backend that refuses the password, as a server answers a wrong one.
struct RefusingReauthentication: ReauthenticationBackend {
    /// Refuses.
    func reauthenticate(with method: ReauthMethod, observer: any SignInFinishObserver) async throws(ReauthFailure) -> ReauthOutcome {
        throw .signIn(.wrongCredentials)
    }
}


/// A scene's permission request remains in an app-owned wait until the fixture answers it.
actor HeldFirstRunPermission: NotificationPresenter {
    /// The diagnosed permission before and after the fixture's answer.
    private var reading = PresenterAuthorization.notDetermined
    /// The one answer the fixture sends, including when the answer arrives before the consumer starts.
    private let answer = TrackedStream<AuthorizationRequestOutcome>.makeStream(bufferingPolicy: .bufferingNewest(1))

    /// The current fixture permission.
    func authorization() async -> PresenterAuthorization { reading }

    /// A tracked wait, without opening an operating-system prompt.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        for await value in answer.stream {
            return value
        }
        return .abandoned
    }

    /// Declines the fixture request explicitly.
    func decline() {
        reading = .denied
        answer.continuation.yield(.notGranted)
    }

    /// Nothing delivered.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] { [] }

    /// No notification is posted.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {}

    /// Nothing to remove.
    func remove(_ identifiers: [NotificationIdentifier]) async {}
}


/// Fails the first-run overview read until the fixture gives the real reader back.
private actor FirstRunReviewReader: SnapshotReading {
    /// The actual signed-in account's in-memory fixture readers.
    private let pool: ReaderPool
    /// Whether a read can reach those readers.
    private var allowsReads = false

    /// Starts with a busy local overview.
    init(pool: ReaderPool) { self.pool = pool }

    /// Allows the next Retry to run the production query.
    func permitReads() { allowsReads = true }

    /// Reads one snapshot or fails as a busy store would.
    func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Versioned<Value> {
        guard allowsReads else { throw .busy }
        return try await pool.read(body)
    }
}

/// Creates the display fixture and holds the write that would record its confirmation.
private actor HeldFirstRunRecovery: SecurityOperating {
    /// The last group used by the confirmation field.
    nonisolated static let lastGroup = "yzab"
    /// The sample text the fake action returns.
    nonisolated private static let displayed = "abcd efgh jkmn pqrs tuvw xyza bcde fghj kmnp qrst uvwx yzab"
    /// The injected local result, delivered once the pending state has been photographed.
    private let answer = TrackedStream<SecurityResult>.makeStream(bufferingPolicy: .bufferingNewest(1))

    /// Returns the synthetic key and awaits the explicit result of its confirmation.
    func perform(_ action: SecurityAction, consent: DestructiveConsent?, responder: any UIAResponder) async -> SecurityResult {
        switch action {
        case .setUpRecovery:
            return .completed(.recoveryKeyCreated(RecoveryKeyText(Self.displayed)))
        case .confirmRecoveryKeySaved:
            for await result in answer.stream {
                return result
            }
            return .failed(.internalFault)
        default:
            return .failed(.internalFault)
        }
    }

    /// Refuses the fixture write after the pending frame.
    func refuse() {
        answer.continuation.yield(.failed(.internalFault))
    }
}
