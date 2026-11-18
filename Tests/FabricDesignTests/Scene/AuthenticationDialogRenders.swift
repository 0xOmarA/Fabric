import AppKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The sheets an account operation asks through (DESIGN 3.22.10) as the window shows them: an interactive-authentication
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
    /// The stages: the password, the password the server refused, the terms and a browser step.
    @Test func authenticationStagesRenderAsSignInPagesInTheSheet() async throws {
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
        written.forEach(Self.expectSignInPageInTheSheet)
    }

    /// Sign In Again with the server's browser method and the password, and after the server refused the password. Its
    /// Cancel, pressed while no attempt runs, closes the sheet once.
    @Test func signInAgainRendersAsASignInPageInTheSheet() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "authentication-dialogs")
        let options = try SetupRenderPages.oauth(createsAccounts: false, deviceGrant: false, legacy: [LoginFlow(type: .password)])
        let states: [(state: String, refused: Bool, said: String)] = [
            ("sign-in-again", false, AuthCopy.reauthExplanation),
            ("sign-in-again-refused", true, SetupCopy.wrongPassword),
        ]
        var written: [DialogSheetRender] = []
        let closes = CloseCount()
        var closedOnce: Bool?

        // Act
        for entry in states {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let model = ReauthenticationModel(backend: RefusingReauthentication(), options: options)
                let controller = FormHosting.reauthentication(model, options: .fixed(.standard)) { closes.count += 1 }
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
        if appearance == .light, state == "confirm-password" || state == "sign-in-again" {
            try sideBySide(output, state: state)
        }
        return DialogSheetRender(
            window: window, output: output, title: title, said: said, asked: controller.preferredContentSize, primary: pageView.trailingButton?.frame)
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
