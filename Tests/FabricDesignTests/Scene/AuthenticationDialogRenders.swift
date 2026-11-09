import AppKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The dialogs an account operation asks through (DESIGN 3.22.10) as the window shows them, in Slack's dialog: an
/// interactive-authentication stage (the password, refused once; the terms; a browser step) and Sign In Again (its
/// methods, and a refused password), light and dark, each from the production controller in the production sheet
/// window (`FormHosting`). Each render
/// is checked from its sidecar: the stage's title is the sheet's heading at Slack's 28 by 24 pt inset, the dialog is
/// 420 pt wide (the short form), and its buttons are Slack's 36 pt. The password renders are also written beside Slack's
/// Create a channel dialog (`channel-management/005` light, `010` dark), resampled to 2x, top-aligned, so a point
/// measures the same on both sides; a Mac without the captures gets the renders alone (DESIGN.md 5.6).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AuthenticationDialogRenders {
    /// The stages: the password, the password the server refused, the terms and a browser step.
    @Test func authenticationStagesRenderAsSlacksDialog() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "authentication-dialogs")
        let page = try #require(URL(string: "https://example.org/_matrix/client/v3/auth/m.login.sso/fallback/web?session=s"))
        let terms = try Self.termsPolicies()
        let stages: [(state: String, request: UIAStageRequest, said: String)] = [
            ("confirm-password", UIAStageRequest(session: nil, step: .collectPassword(.user("noor")), previousAttempt: .none), "Confirm Your Password"),
            (
                "confirm-password-refused", UIAStageRequest(session: nil, step: .collectPassword(.user("noor")), previousAttempt: .rejected(.forbidden)),
                "The server did not accept that"
            ),
            ("accept-terms", UIAStageRequest(session: nil, step: .acceptTerms(terms), previousAttempt: .none), "Terms of Service"),
            ("continue-in-browser", UIAStageRequest(session: nil, step: .completeInBrowser(page, .fallback(.sso)), previousAttempt: .none), "Continue in Browser"),
        ]
        var written: [(RenderOutput, String, String)] = []

        // Act
        for entry in stages {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let activity = Activity.tracked()
                let model = UIAStageModel()
                let request = entry.request
                let asking: @MainActor () async -> Void = {
                    _ = await model.respond(to: request)
                }
                activity.root("test.uiaExchange", operation: asking)
                await activity.quiescent()
                let window = FormHosting.dialogWindow(FormHosting.authenticationStage(model))
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                let key = try RenderKey(surface: "s22-dialogs", state: entry.state, appearance: appearance)
                let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                written.append((output, AuthCopy.stageTitle(entry.request), entry.said))
                if entry.state == "confirm-password" {
                    try Self.sideBySide(output, appearance: appearance, state: entry.state)
                }
                model.cancel()
                await activity.quiescent()
            }
        }

        // Assert
        #expect(written.count == stages.count * 2)
        for (output, title, said) in written {
            Self.expectSlacksDialog(output, title: title)
            #expect(RenderedText.contains(said, in: output.sidecar), "\(said) not drawn in \(output.png.lastPathComponent)")
        }
    }

    /// Sign In Again with the password, and after the server refused it. Its close ×, pressed as VoiceOver presses it in
    /// the rendered window, closes the sheet once (the window's `closeForm`).
    @Test func signInAgainRendersAsSlacksDialog() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "authentication-dialogs")
        let profile = HomeserverProfile(
            baseURL: try HomeserverURL(validating: "https://example.org"), identityServer: .none, versions: SupportedVersions(versions: ["v1.1", "v1.11"]),
            auth: .legacy(LoginFlows(flows: [LoginFlow(type: .password)])))
        let states: [(state: String, refused: Bool, said: String)] = [
            ("sign-in-again", false, AuthCopy.reauthExplanation),
            ("sign-in-again-refused", true, AuthCopy.reauthNotice(.signIn(.wrongCredentials))),
        ]
        var written: [(RenderOutput, String)] = []
        let closes = CloseCount()
        var pressed: Bool?

        // Act
        for entry in states {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let model = ReauthenticationModel(backend: RefusingReauthentication(), options: SignInOptions(profile))
                if entry.refused {
                    model.reauthenticate(password: "wrong")
                    await model.settled()
                }
                let window = FormHosting.dialogWindow(FormHosting.reauthentication(model) { closes.count += 1 })
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                let key = try RenderKey(surface: "s22-dialogs", state: entry.state, appearance: appearance)
                let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                written.append((output, entry.said))
                if !entry.refused {
                    try Self.sideBySide(output, appearance: appearance, state: entry.state)
                }
                if pressed == nil, let content = window.contentView {
                    pressed = Self.pressButton(labelled: PrefsSheetCopy.close, under: content)
                }
            }
        }

        // Assert
        #expect(pressed == true)
        #expect(closes.count == 1)
        #expect(written.count == states.count * 2)
        for (output, said) in written {
            Self.expectSlacksDialog(output, title: AuthCopy.reauthTitle)
            #expect(RenderedText.contains(said, in: output.sidecar), "\(said) not drawn in \(output.png.lastPathComponent)")
        }
    }

    /// Expects `output` to draw Slack's short dialog titled `title`, in the window the app shows it in: 420 pt wide, the
    /// title its heading at the dialog's 28 pt side and 24 pt top insets, every footer button 36 pt tall, and the window
    /// ending 24 pt under the footer (a window that also counted its title bar would end 28 pt lower, blank).
    private static func expectSlacksDialog(_ output: RenderOutput, title: String) {
        let name = output.png.lastPathComponent
        #expect(output.sidecar.render.size.width == 420, "\(name) is \(output.sidecar.render.size.width) pt wide")
        let headings = output.sidecar.drawnText.filter { $0.role == "AXHeading" }
        #expect(headings.map(\.text) == [title], "\(name) headings: \(headings.map(\.text))")
        if let heading = headings.first {
            #expect(heading.frame.x == 28, "\(name) title at x \(heading.frame.x)")
            #expect(abs(heading.frame.y - 24) <= 1, "\(name) title at y \(heading.frame.y)")
        }
        let buttons = output.sidecar.drawnText.filter { $0.role == NSAccessibility.Role.button.rawValue && $0.text != "Close" }
        #expect(!buttons.isEmpty, "\(name) draws no button")
        for button in buttons {
            #expect(button.frame.height == 36, "\(name) \(button.text) is \(button.frame.height) pt tall")
        }
        if let footer = buttons.map({ $0.frame.y + $0.frame.height }).max() {
            let height = Double(output.sidecar.render.size.height)
            #expect(abs(height - footer - 24) <= 1, "\(name) is \(height) pt tall, its footer ends at \(footer)")
        }
    }

    /// Presses the button labelled `label` among `root`'s accessibility descendants as VoiceOver presses it, and returns
    /// what the press answered, nil when no such button is there. Hosted SwiftUI's elements are private classes that
    /// answer the accessibility messages without declaring the protocol (the render turned them on), so they are asked by
    /// name, as `DrawnTextReader` asks them.
    private static func pressButton(labelled label: String, under root: NSView) -> Bool? {
        var pending: [Any] = root.accessibilityChildren() ?? []
        var visited = 0
        while let next = pending.popLast(), visited < 5_000 {
            visited += 1
            guard let node = next as? NSObject else {
                continue
            }
            let answer = { (key: String) in node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil }
            if answer("accessibilityRole") as? String == NSAccessibility.Role.button.rawValue, answer("accessibilityLabel") as? String == label {
                return answer("accessibilityPerformPress") as? Bool
            }
            pending += answer("accessibilityChildren") as? [Any] ?? []
        }
        return nil
    }

    /// Writes the side-by-side PNG of `output` beside Slack's Create a channel dialog in `appearance`, when the capture
    /// is on this Mac: `channel-management/005` (light, a 1.85x capture) or `010` (dark, about 1.23x), each cropped to
    /// the dialog and resampled to 2x.
    private static func sideBySide(_ output: RenderOutput, appearance: FabricTestHarness.DesignAppearance, state: String) throws {
        let (reference, crop, scale): (String, CGRect, CGFloat) =
            switch appearance {
            case .dark: ("channel-management/010-create-channel-modal-step1-name-dark.png", CGRect(x: 15, y: 43, width: 650, height: 369), 2 * 527 / 650)
            case .light: ("channel-management/005-create-channel-modal-step1-name-light.png", CGRect(x: 54, y: 46, width: 972, height: 552), CroppedSideBySide.dialogCaptureScale)
            }
        let capture = DesignPaths.mainCheckout(of: DesignRepository.root).appending(path: ".build/design-refs/slack/\(reference)")
        let mode = appearance == .dark ? "dark" : "light"
        let target = output.png.deletingLastPathComponent().appending(path: "\(state).\(mode).side-by-side.png")
        if FileManager.default.fileExists(atPath: capture.path(percentEncoded: false)) {
            try CroppedSideBySide.write(reference: capture, crop: crop, scale: scale, render: output.png, to: target)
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

/// How many times a sheet's close ran.
@MainActor
private final class CloseCount {
    /// The closes so far.
    var count = 0
}

/// A server that refuses every password re-authentication as a wrong password.
private struct RefusingReauthentication: ReauthenticationBackend {
    /// Refuses.
    func reauthenticate(with method: ReauthMethod) async throws(ReauthFailure) -> ReauthOutcome {
        throw .signIn(.wrongCredentials)
    }
}
