import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The interactive authentication of a parked account operation in the composed app (EI 1.9, ES 1.4.5, DESIGN
/// 3.22.12): Settings' operations run in the account's owner and ask through the window's one stage sheet. A browser
/// step (`m.oauth`, `m.login.sso`, any stage Fabric does not know) opens its page in the default browser on Continue in
/// Browser and resubmits the session alone on Done; a server that still lists the stage asks again, never spinning; a
/// flow the sheet cannot finish is never chosen when the server offers another, and a challenge with none ends the
/// operation typed without asking.
///
/// Weaker oracle for the server: the wire answers as a spec-following homeserver would (the scene has no network);
/// tuwunel's own UIA is the integration suite's.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ParkedAuthenticationCompositionTests {
    /// The path of a device sign-out.
    static let deleteDevicesPath = "/_matrix/client/v3/delete_devices"
    /// The path of the cross-signing keys upload.
    static let uploadPath = "/_matrix/client/v3/keys/device_signing/upload"
    /// The device the account signs out.
    static let oldDevice = try! DeviceId("OLDLAPTOP")
    /// The server's answer for something it does not have.
    static let notFound = #"{"errcode":"M_NOT_FOUND","error":"Not found"}"#
    /// The scene's homeserver, whose fallback pages the browser steps open.
    static let homeserver = "https://offline.invalid"

    /// Whether the sheet shows a stage to answer (not idle, and not checking an answer given).
    static func asks(_ state: UIAStageState) -> Bool {
        switch state {
        case .asking, .acceptingTerms, .unconfirmed: true
        case .idle, .checking: false
        }
    }

    /// An account that can only confirm itself through single sign-on signs a device out: the sheet shows the browser
    /// step, Continue in Browser opens the stage's fallback page, and Done sends `POST /delete_devices` again with an
    /// `auth` of the session alone, which the server accepts.
    @Test func deviceSignOutCompletesThroughSSOFallback() async throws {
        // Arrange
        let open = try await Self.launch()
        open.scene.transport.answer(.post, Self.deleteDevicesPath, status: 200, body: "{}")
        open.scene.transport.answerOnce(.post, Self.deleteDevicesPath, status: 401, body: Self.challenge(stage: "m.login.sso", session: "sso-session"))
        let sessions = try await Self.sessions(of: open)
        let stages = open.session.settings.stages
        sessions.requestSignOut(of: [Self.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { Self.asks(stages.state) || sessions.state.notice != nil }
        let asked = stages.state

        // Act
        stages.openBrowserPage()
        await open.scene.settle { Self.asks(stages.state) || sessions.state.notice != nil }
        let afterOpening = Self.browserStep(of: stages.state)
        stages.finishBrowserStep()
        await open.scene.settle { sessions.state.notice != nil || Self.asks(stages.state) }
        let notice = sessions.state.notice
        let bodies = open.scene.transport.requests(.post, Self.deleteDevicesPath)
        let opened = try Self.recorder(of: open).openedInBrowser
        await open.close()

        // Assert
        let page = try #require(URL(string: "\(Self.homeserver)/_matrix/client/v3/auth/m.login.sso/fallback/web?session=sso-session"))
        let request = UIAStageRequest(session: try UIASessionID("sso-session"), step: .completeInBrowser(page, .fallback(.sso)), previousAttempt: .none)
        #expect(asked == .asking(request))
        #expect(afterOpening == .opened)
        #expect(opened == [page])
        #expect(notice == .signedOut(count: 1))
        #expect(bodies.count == 2)
        #expect(Self.auth(of: bodies.last) == ["session": "sso-session"])
    }

    /// Resetting the identity on a server that confirms it on its account page (`m.oauth`, the stage of a
    /// cross-signing reset): the sheet shows the browser step, Continue in Browser opens the stage's `url`, and Done
    /// uploads the keys again with an `auth` of exactly the session, which the server accepts; the reset then goes on
    /// past its authentication, the sheet saying Checking… and the action still running its journal. The journal's later steps
    /// (the own key query, signatures, secret storage, backup) are EI 1.28's and its tests'.
    @Test func resetIdentityCompletesThroughTheOAuthStage() async throws {
        // Arrange
        let open = try await Self.launch()
        let transport = open.scene.transport
        let account = "https://offline.invalid/account/reset"
        transport.answer(.post, Self.uploadPath, status: 200, body: "{}")
        transport.answerOnce(
            .post, Self.uploadPath, status: 401,
            body: #"{"session":"oauth-session","flows":[{"stages":["m.oauth"]}],"params":{"m.oauth":{"url":"\#(account)"}}}"#)
        transport.answer(.get, pathPrefix: "/_matrix/client/v3/user/", status: 404, body: Self.notFound)
        transport.answer(.get, "/_matrix/client/v3/room_keys/version", status: 404, body: Self.notFound)
        let actions = open.session.settings.securityActions
        let stages = open.session.settings.stages
        actions.begin(.resetIdentity)
        actions.confirm()
        await open.scene.settle { Self.asks(stages.state) || Self.hasFinished(actions.state) }
        let asked = stages.state

        // Act
        stages.openBrowserPage()
        await open.scene.settle { Self.asks(stages.state) || Self.hasFinished(actions.state) }
        let afterOpening = Self.browserStep(of: stages.state)
        stages.finishBrowserStep()
        await open.scene.settle { transport.count(.post, Self.uploadPath) >= 2 || Self.asks(stages.state) || Self.hasFinished(actions.state) }
        let bodies = transport.requests(.post, Self.uploadPath)
        let sheet = stages.state
        let action = actions.state
        let opened = try Self.recorder(of: open).openedInBrowser
        await open.close()

        // Assert
        let page = try #require(URL(string: account))
        let request = UIAStageRequest(session: try UIASessionID("oauth-session"), step: .completeInBrowser(page, .accountManagement), previousAttempt: .none)
        #expect(asked == .asking(request))
        #expect(afterOpening == .opened)
        #expect(opened == [page])
        #expect(bodies.count == 2)
        #expect(Self.auth(of: bodies.last) == ["session": "oauth-session"])
        #expect({ if case .checking = sheet { true } else { false } }(), "the sheet says Checking… while the reset goes on: \(sheet)")
        #expect(action == .running(.resetIdentity))
    }

    /// Done while the server still lists the browser stage asks again, with the step back at Continue in Browser and
    /// the sheet saying the server has not confirmed yet; opening the page again and Done then complete the sign-out.
    @Test func browserStepTheServerHasNotConfirmedIsAskedAgain() async throws {
        // Arrange
        let open = try await Self.launch()
        let transport = open.scene.transport
        let challenge = Self.challenge(stage: "m.login.sso", session: "sso-session")
        transport.answer(.post, Self.deleteDevicesPath, status: 200, body: "{}")
        transport.answerOnce(.post, Self.deleteDevicesPath, status: 401, body: challenge)
        transport.answerOnce(.post, Self.deleteDevicesPath, status: 401, body: challenge)
        let sessions = try await Self.sessions(of: open)
        let stages = open.session.settings.stages
        sessions.requestSignOut(of: [Self.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { Self.asks(stages.state) || sessions.state.notice != nil }
        stages.openBrowserPage()
        await open.scene.settle { Self.asks(stages.state) || sessions.state.notice != nil }

        // Act
        stages.finishBrowserStep()
        await open.scene.settle { Self.asks(stages.state) || sessions.state.notice != nil }
        let unconfirmed = stages.state
        stages.openBrowserPage()
        await open.scene.settle { Self.asks(stages.state) || sessions.state.notice != nil }
        stages.finishBrowserStep()
        await open.scene.settle { sessions.state.notice != nil || Self.asks(stages.state) }
        let notice = sessions.state.notice
        let requests = transport.count(.post, Self.deleteDevicesPath)
        let opened = try Self.recorder(of: open).openedInBrowser
        await open.close()

        // Assert
        guard case .asking(let request) = unconfirmed else {
            Issue.record("the unconfirmed step was not asked again: \(unconfirmed)")
            return
        }
        #expect(request.browser == .unconfirmed)
        #expect(AuthCopy.stageRejection(request) == "The server hasn't confirmed yet.")
        #expect(opened.count == 2)
        #expect(requests == 3)
        #expect(notice == .signedOut(count: 1))
    }

    /// A stage type Fabric does not know opens its fallback page, and cancelling the sheet then ends the sign-out as
    /// cancelled by the user, with nothing sent again.
    @Test func unknownStageUsesTheFallbackAndCancelEndsTyped() async throws {
        // Arrange
        let open = try await Self.launch()
        open.scene.transport.answer(
            .post, Self.deleteDevicesPath, status: 401, body: Self.challenge(stage: "org.example.custom", session: "custom-session"))
        let sessions = try await Self.sessions(of: open)
        let stages = open.session.settings.stages
        sessions.requestSignOut(of: [Self.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { Self.asks(stages.state) || sessions.state.notice != nil }
        stages.openBrowserPage()
        await open.scene.settle { Self.asks(stages.state) || sessions.state.notice != nil }

        // Act
        stages.cancel()
        await open.scene.settle { sessions.state.notice != nil || Self.asks(stages.state) }
        let notice = sessions.state.notice
        let requests = open.scene.transport.count(.post, Self.deleteDevicesPath)
        let opened = try Self.recorder(of: open).openedInBrowser
        let left = try await open.scene.intentStates("account.deleteDevices", of: open.account.key)
        await open.close()

        // Assert
        let page = try #require(URL(string: "\(Self.homeserver)/_matrix/client/v3/auth/org.example.custom/fallback/web?session=custom-session"))
        #expect(opened == [page])
        #expect(notice == .cancelled)
        #expect(requests == 1)
        #expect(left == [])
    }

    /// A server that lists an email flow before a password flow gets the password: the sheet asks for it once, and the
    /// device is signed out with an `m.login.password` stage.
    @Test func deviceSignOutWithEmailFirstFlowCompletesWithPassword() async throws {
        // Arrange
        let open = try await Self.launch()
        let transport = open.scene.transport
        transport.answer(.post, Self.deleteDevicesPath, status: 200, body: "{}")
        transport.answerOnce(
            .post, Self.deleteDevicesPath, status: 401,
            body: #"{"session":"mixed","flows":[{"stages":["m.login.email.identity"]},{"stages":["m.login.password"]}],"params":{}}"#)
        let sessions = try await Self.sessions(of: open)
        let stages = open.session.settings.stages
        sessions.requestSignOut(of: [Self.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { Self.asks(stages.state) || sessions.state.notice != nil }
        let asked = stages.state

        // Act
        stages.submitPassword("correct horse")
        await open.scene.settle { sessions.state.notice != nil || Self.asks(stages.state) }
        let notice = sessions.state.notice
        let bodies = transport.requests(.post, Self.deleteDevicesPath)
        let sheet = stages.state
        await open.close()

        // Assert
        guard case .asking(let request) = asked else {
            Issue.record("the sheet was not asked: \(asked)")
            return
        }
        #expect(request.step == .collectPassword(.user(AppScene.me.rawValue)))
        #expect(sheet == .idle)
        #expect(notice == .signedOut(count: 1))
        #expect(bodies.count == 2)
        guard case .object(let auth)? = Self.auth(of: bodies.last) else {
            Issue.record("the second sign-out carried no auth object")
            return
        }
        #expect(auth["type"] == "m.login.password")
        #expect(auth["session"] == "mixed")
    }

    /// A wrong password: the server answers it with the same challenge and `M_FORBIDDEN`, and the sheet asks for the
    /// password again with the refusal marked (what the host's sign-out line cancels on); cancelling then ends the
    /// sign-out cancelled with the one wrong attempt sent.
    @Test func refusedPasswordIsAskedAgainMarkedRefused() async throws {
        // Arrange
        let open = try await Self.launch()
        let transport = open.scene.transport
        transport.answer(
            .post, Self.deleteDevicesPath, status: 401,
            body: #"{"errcode":"M_FORBIDDEN","error":"Invalid password","session":"pw","completed":[],"flows":[{"stages":["m.login.password"]}],"params":{}}"#)
        transport.answerOnce(.post, Self.deleteDevicesPath, status: 401, body: Self.challenge(stage: "m.login.password", session: "pw"))
        let sessions = try await Self.sessions(of: open)
        let stages = open.session.settings.stages
        sessions.requestSignOut(of: [Self.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { Self.asks(stages.state) || sessions.state.notice != nil }

        // Act
        stages.submitPassword("wrong horse")
        await open.scene.settle { Self.asks(stages.state) || sessions.state.notice != nil }
        let askedAgain = stages.state
        stages.cancel()
        await open.scene.settle { sessions.state.notice != nil || Self.asks(stages.state) }
        let notice = sessions.state.notice
        let requests = transport.count(.post, Self.deleteDevicesPath)
        await open.close()

        // Assert
        let request = UIAStageRequest(
            session: try UIASessionID("pw"), step: .collectPassword(.user(AppScene.me.rawValue)), previousAttempt: .rejected(.forbidden))
        #expect(askedAgain == .asking(request))
        #expect(notice == .cancelled)
        #expect(requests == 2)
    }

    /// A server whose only flow needs an email address, which a parked operation cannot validate, ends the sign-out
    /// with the typed reason without showing the sheet: one request, no stage asked, and no intent left in the lane.
    @Test func deviceSignOutWithOnlyAnEmailFlowEndsWithoutAsking() async throws {
        // Arrange
        let open = try await Self.launch()
        open.scene.transport.answer(
            .post, Self.deleteDevicesPath, status: 401, body: Self.challenge(stage: "m.login.email.identity", session: "email-session"))
        let sessions = try await Self.sessions(of: open)
        let stages = open.session.settings.stages

        // Act
        sessions.requestSignOut(of: [Self.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { sessions.state.notice != nil || Self.asks(stages.state) }
        let notice = sessions.state.notice
        let sheet = stages.state
        let requests = open.scene.transport.count(.post, Self.deleteDevicesPath)
        let left = try await open.scene.intentStates("account.deleteDevices", of: open.account.key)
        await open.close()

        // Assert
        let flows = [UIAFlow(stages: [.emailIdentity])]
        #expect(notice == .failed(.authenticationUnavailable(.unsupported(flows))))
        #expect(sheet == .idle)
        #expect(requests == 1)
        #expect(left == [])
    }

    /// Resetting the identity on a server whose flow is a password then `m.login.dummy`: the sheet asks for the
    /// password once, and when the server has completed it the reset sends the dummy stage by itself, with the session
    /// and no second stage asked (the sheet says Checking… while the reset goes on), instead of ending as if the server
    /// had refused an answer Fabric never sent.
    @Test func resetIdentitySendsTheDummyStageAfterThePassword() async throws {
        // Arrange
        let open = try await Self.launchForReset()
        let transport = open.scene.transport
        transport.answer(.post, Self.uploadPath, status: 200, body: "{}")
        transport.answerOnce(.post, Self.uploadPath, status: 401, body: Self.passwordThenDummy(completed: []))
        transport.answerOnce(.post, Self.uploadPath, status: 401, body: Self.passwordThenDummy(completed: ["m.login.password"]))
        let actions = open.session.settings.securityActions
        let stages = open.session.settings.stages
        actions.begin(.resetIdentity)
        actions.confirm()
        await open.scene.settle { Self.showsAuthenticationSheet(open.window.form, of: stages) || Self.hasFinished(actions.state) }

        // Act
        stages.submitPassword("correct horse")
        await open.scene.settle { transport.count(.post, Self.uploadPath) >= 3 || Self.hasFinished(actions.state) }
        let rested = await open.scene.rest()
        let bodies = transport.requests(.post, Self.uploadPath)
        let sheets = open.window.statistics.authenticationSheets
        let askedAgain = Self.asks(stages.state)
        await open.close()

        // Assert
        #expect(bodies.count == 3)
        guard case .object(let password)? = Self.auth(of: bodies.dropLast().last) else {
            Issue.record("the second upload carried no auth object")
            return
        }
        #expect(password["type"] == "m.login.password")
        #expect(Self.auth(of: bodies.last) == ["type": "m.login.dummy", "session": "reset"])
        #expect(rested == .resting)
        #expect(sheets == 1)
        #expect(!askedAgain, "the sheet asked again after the password: \(stages.state)")
    }

    /// A server that lists `m.login.dummy` again after it was sent, with nothing more completed, gets it once: the reset
    /// ends with the typed no-progress reason, with three uploads and no second sheet.
    @Test func resetIdentitySendsARepeatedDummyStageOnce() async throws {
        // Arrange
        let open = try await Self.launchForReset()
        let transport = open.scene.transport
        transport.answer(.post, Self.uploadPath, status: 200, body: "{}")
        transport.answerOnce(.post, Self.uploadPath, status: 401, body: Self.passwordThenDummy(completed: []))
        transport.answerOnce(.post, Self.uploadPath, status: 401, body: Self.passwordThenDummy(completed: ["m.login.password"]))
        transport.answerOnce(.post, Self.uploadPath, status: 401, body: Self.passwordThenDummy(completed: ["m.login.password"]))
        let actions = open.session.settings.securityActions
        let stages = open.session.settings.stages
        actions.begin(.resetIdentity)
        actions.confirm()
        await open.scene.settle { Self.showsAuthenticationSheet(open.window.form, of: stages) || Self.hasFinished(actions.state) }

        // Act
        stages.submitPassword("correct horse")
        await open.scene.settle { Self.hasFinished(actions.state) && open.window.form == nil }
        let rested = await open.scene.rest()
        let action = actions.state
        let bodies = transport.requests(.post, Self.uploadPath)
        let sheets = open.window.statistics.authenticationSheets
        await open.close()

        // Assert
        #expect(action == .finished(.resetIdentity, .failed(.connection(.authenticationUnavailable(.noProgress(.dummy))))))
        #expect(bodies.count == 3)
        #expect(Self.auth(of: bodies.last) == ["type": "m.login.dummy", "session": "reset"])
        #expect(rested == .resting)
        #expect(sheets == 1)
    }

    /// An identity reset whose server asks for `m.login.terms` with an empty `policies` object answers it by itself:
    /// the second upload carries `{type, session}`, and no sheet is shown.
    @Test func resetIdentityAnswersPolicyFreeTermsWithoutASheet() async throws {
        // Arrange
        let open = try await Self.launchForReset()
        let transport = open.scene.transport
        transport.answer(.post, Self.uploadPath, status: 200, body: "{}")
        transport.answerOnce(
            .post, Self.uploadPath, status: 401,
            body: #"{"session":"terms","flows":[{"stages":["m.login.terms"]}],"params":{"m.login.terms":{"policies":{}}}}"#)
        let actions = open.session.settings.securityActions

        // Act
        actions.begin(.resetIdentity)
        actions.confirm()
        await open.scene.settle { transport.count(.post, Self.uploadPath) >= 2 || Self.hasFinished(actions.state) }
        let rested = await open.scene.rest()
        let bodies = transport.requests(.post, Self.uploadPath)
        let sheets = open.window.statistics.authenticationSheets
        await open.close()

        // Assert
        #expect(bodies.count == 2)
        #expect(Self.auth(of: bodies.last) == ["type": "m.login.terms", "session": "terms"])
        #expect(rested == .resting)
        #expect(sheets == 0)
    }

    /// An identity reset whose server confirms it only by email, which the sheet cannot validate, ends with the typed
    /// reason that names the flows, without showing the sheet and with one upload.
    @Test func resetIdentityWithOnlyAnEmailFlowEndsWithoutAsking() async throws {
        // Arrange
        let open = try await Self.launchForReset()
        let transport = open.scene.transport
        transport.answer(.post, Self.uploadPath, status: 401, body: Self.challenge(stage: "m.login.email.identity", session: "email"))
        let actions = open.session.settings.securityActions

        // Act
        actions.begin(.resetIdentity)
        actions.confirm()
        await open.scene.settle { Self.hasFinished(actions.state) }
        let rested = await open.scene.rest()
        let action = actions.state
        let uploads = transport.count(.post, Self.uploadPath)
        let sheets = open.window.statistics.authenticationSheets
        await open.close()

        // Assert
        let flows = [UIAFlow(stages: [.emailIdentity])]
        #expect(action == .finished(.resetIdentity, .failed(.connection(.authenticationUnavailable(.unsupported(flows))))))
        #expect(uploads == 1)
        #expect(rested == .resting)
        #expect(sheets == 0)
    }

    /// A device sign-out whose server asks for `m.login.terms` with policies shows the window's sheet with a box per
    /// policy; ticking every box and Continue answer the stage with `{type, session}`, and the device is signed out.
    @Test func deviceSignOutAsksForTermsInTheSheet() async throws {
        // Arrange
        let open = try await Self.launch()
        let transport = open.scene.transport
        let terms = """
            {"session":"terms","flows":[{"stages":["m.login.terms"]}],"params":{"m.login.terms":{"policies":{            "privacy":{"version":"2","en":{"name":"Privacy","url":"https://offline.invalid/privacy"}},            "tos":{"version":"1","en":{"name":"Terms","url":"https://offline.invalid/tos"}}}}}}
            """
        transport.answer(.post, Self.deleteDevicesPath, status: 200, body: "{}")
        transport.answerOnce(.post, Self.deleteDevicesPath, status: 401, body: terms)
        let sessions = try await Self.sessions(of: open)
        let stages = open.session.settings.stages
        sessions.requestSignOut(of: [Self.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { Self.showsAuthenticationSheet(open.window.form, of: stages) || sessions.state.notice != nil }
        let shownForm = Self.showsAuthenticationSheet(open.window.form, of: stages)

        // Act
        stages.setAccepted("privacy", true)
        stages.setAccepted("tos", true)
        stages.acceptTerms()
        await open.scene.settle { sessions.state.notice != nil && open.window.form == nil }
        let rested = await open.scene.rest()
        let notice = sessions.state.notice
        let bodies = transport.requests(.post, Self.deleteDevicesPath)
        let sheets = open.window.statistics.authenticationSheets
        await open.close()

        // Assert
        #expect(shownForm)
        #expect(rested == .resting)
        #expect(sheets == 1)
        #expect(notice == .signedOut(count: 1))
        #expect(bodies.count == 2)
        #expect(Self.auth(of: bodies.last) == ["type": "m.login.terms", "session": "terms"])
    }

    /// A device sign-out whose server asks for the password shows the stage as a sign-in page (`SetupStageController`,
    /// headed by the account's server) in a sheet on the Settings window, where the sign-out started (DESIGN 3.22.10),
    /// not in a window of its own: titled only to be a sheet, with no title bar buttons, not resizable, 520 pt wide and
    /// exactly as large as the page asks. The password typed into the page and its Continue answer the stage, the sheet
    /// ends and the device is signed out.
    @Test func aPasswordStageIsASignInPageInASheetOnTheSettingsWindow() async throws {
        // Arrange
        let open = try await Self.launch()
        let transport = open.scene.transport
        transport.answer(.post, Self.deleteDevicesPath, status: 200, body: "{}")
        transport.answerOnce(.post, Self.deleteDevicesPath, status: 401, body: Self.challenge(stage: "m.login.password", session: "password"))
        let sessions = try await Self.sessions(of: open)
        let stages = open.session.settings.stages
        let settingsWindow = try #require(open.window.settings?.window)
        sessions.requestSignOut(of: [Self.oldDevice])
        sessions.confirmSignOut()
        await open.scene.settle { Self.showsAuthenticationSheet(open.window.form, of: stages) || sessions.state.notice != nil }
        let form = try #require(open.window.form)
        let page = try #require(form.window.contentViewController as? SetupStageController)
        let server = SetupServer(name: open.account.userId.server.rawValue)
        let shown = (
            Self.showsAuthenticationSheet(form, of: stages), form.sheetParent === settingsWindow, form.window.styleMask,
            form.window.titlebarAppearsTransparent, form.window.frame.size, page.preferredContentSize, page.pageView.page.header,
            page.pageView.page.title
        )

        // Act
        page.pageView.onEdit(.password, "correct horse")
        page.perform(.submitStage)
        await open.scene.settle { sessions.state.notice != nil && open.window.form == nil }
        let rested = await open.scene.rest()
        let ended = open.window.form == nil
        let notice = sessions.state.notice
        let bodies = transport.requests(.post, Self.deleteDevicesPath)
        await open.close()

        // Assert
        #expect(shown.0)
        #expect(shown.1)
        #expect(shown.2 == [.titled, .fullSizeContentView])
        #expect(shown.3)
        #expect(shown.4 == shown.5 && shown.5.width == SetupStageController.width, "window \(shown.4), page \(shown.5)")
        #expect(shown.6 == .serverTile(server))
        #expect(shown.7 == SetupCopy.confirmPasswordTitle)
        #expect(rested == .resting)
        #expect(ended)
        #expect(notice == .signedOut(count: 1))
        guard case .object(let auth)? = Self.auth(of: bodies.last) else {
            Issue.record("the second sign-out carried no auth object")
            return
        }
        #expect(auth["type"] == "m.login.password")
        #expect(auth["password"] == "correct horse")
    }

    /// Launches the window for an identity reset: the server has no cross-signing keys and no backup, so the reset
    /// reaches its keys upload.
    static func launchForReset() async throws -> OpenWindow {
        let open = try await Self.launch()
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v3/user/", status: 404, body: Self.notFound)
        open.scene.transport.answer(.get, "/_matrix/client/v3/room_keys/version", status: 404, body: Self.notFound)
        return open
    }

    /// The keys upload's challenge of the one flow password then `m.login.dummy`, in session `reset`, with
    /// `completed` done.
    static func passwordThenDummy(completed: [String]) -> String {
        let done = completed.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"session":"reset","completed":[\#(done)],"flows":[{"stages":["m.login.password","m.login.dummy"]}],"params":{}}"#
    }

    /// Whether `form` is the window's authentication sheet of `stages`.
    static func showsAuthenticationSheet(_ form: PresentedForm?, of stages: UIAStageModel) -> Bool {
        guard case .authentication(let shown)? = form?.kind else {
            return false
        }
        return shown === stages
    }

    /// The `auth` member of `request`'s JSON body, or `nil` when it has none.
    static func auth(of request: SeenRequest?) -> JSONValue? {
        guard case .object(let body)? = request?.json else {
            return nil
        }
        return body["auth"]
    }

    /// Launches the window over an account with one room and waits until its owner runs.
    static func launch() async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        return open
    }

    /// The window's Settings › Accounts sessions of the shown account, listed with this device and `OLDLAPTOP`; from the
    /// first sign-out request on, the server lists this device alone, so a sign-out's read-back finds `OLDLAPTOP` gone.
    /// The server is a legacy one (no `/auth_metadata`), so the account policy lets a sign-out go out natively (owner
    /// decision 15).
    static func sessions(of open: OpenWindow) async throws -> SessionsModel {
        let devicesPath = "/_matrix/client/v3/devices"
        open.scene.transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 404, body: SettingsCompositionTests.noOAuth)
        open.scene.transport.answer(.get, devicesPath, status: 200, body: SettingsCompositionTests.devices(["APPROLEDEV", "OLDLAPTOP"]))
        open.scene.transport.answer(
            .get, devicesPath, status: 200, body: SettingsCompositionTests.devices(["APPROLEDEV"]), onceStarted: .post, deleteDevicesPath)
        open.window.openSettings(.account(try #require(open.window.session).surface.key, tab: .devices))
        let sessions = open.session.settings.sessions
        await open.scene.settle { sessions.state.listing != .loading }
        guard case .listed = sessions.state.listing else {
            throw ParkedAuthenticationSceneError.notListed(sessions.state.listing)
        }
        return sessions
    }

    /// A challenge of the one flow `[stage]` in `session`.
    static func challenge(stage: String, session: String) -> String {
        #"{"session":"\#(session)","flows":[{"stages":["\#(stage)"]}],"params":{}}"#
    }

    /// The off-screen recorder of the scene's windows.
    static func recorder(of open: OpenWindow) throws -> SurfaceRecorder {
        guard case .offscreen(let recorder) = open.scene.parts.presentation else {
            throw ParkedAuthenticationSceneError.onScreen
        }
        return recorder
    }

    /// Where the browser step the sheet shows stands, or `nil` when it shows no browser step.
    static func browserStep(of state: UIAStageState) -> BrowserStepState? {
        guard case .asking(let request) = state, case .completeInBrowser = request.step else {
            return nil
        }
        return request.browser
    }

    /// Whether a security action finished.
    static func hasFinished(_ state: SecurityActionState) -> Bool {
        if case .finished = state {
            return true
        }
        return false
    }
}

/// Why a parked-authentication scene could not be read.
enum ParkedAuthenticationSceneError: Error {
    /// The scene's windows are on screen, so nothing records what they would open.
    case onScreen
    /// The sessions pane's first list ended so instead of listing the sessions.
    case notListed(SessionsListing)
}
