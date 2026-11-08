import AppKit
import FabricAPI
import FabricAccount
import FabricCore
import Testing

@testable import FabricUI

/// The setup window's pages (DESIGN 3.22, 3.23) as `SetupPages` and `FirstRunPlan` work them out from the sign-in
/// options and state, and the window's geometry as `SetupWindowController` lays a page out.
@MainActor
struct SetupPagesTests {
    /// The context of a method page reached from step 1 with a server address.
    nonisolated static let named = SetupContext(serverName: "example.org", values: [.server: "example.org"])

    /// A legacy server with every method: the password, two identity providers and sign-in codes, its reset and
    /// registration probes answered with an offer.
    nonisolated static func everyMethod() -> SignInOptions {
        SignInOptions(
            AuthFixtures.legacyProfile([
                LoginFlow(type: .password),
                LoginFlow(type: .sso, identityProviders: [IdentityProvider(id: "github", name: UserText("GitHub")), IdentityProvider(id: "gitlab", name: UserText("GitLab"))]),
                LoginFlow(type: .token, getLoginToken: true),
            ])
        ).applying(.offered(.email), gaveUp: false).applying(registration: .offered(RegistrationOffer(flows: [])), gaveUp: false)
    }

    /// The kind of each part, in order, so a test reads the page's order at a glance.
    static func kinds(_ page: SetupPage) -> [String] {
        page.parts.map { part in
            switch part {
            case .field(let field): "field:\(field.id)"
            case .regionPopUp: "region"
            case .trailingLink(let link): "trailing:\(link.title)"
            case .centredLink(let link): "centred:\(link.title)"
            case .divider: "or"
            case .method(let method): "method:\(method.title)"
            case .createAccount(let link, _): "create:\(link.title)"
            case .otherOptions(let links): "options:\(links.map(\.title).joined(separator: "|"))"
            case .otherOption(let link): "option:\(link.title)"
            case .line(let line): "line:\(line.text)"
            case .notice(let notice): "notice:\(notice.sentence)"
            case .qrCode: "qr"
            case .grantCode: "code"
            case .spinner: "spinner"
            case .agreement: "agreement"
            case .checkbox: "checkbox"
            case .recoveryKey: "key"
            }
        }
    }

    /// The method page of a server with every method keeps 3.22.5's one order: the account and password fields,
    /// Forgot Password? under them, the "or" divider, the providers, Create Account… with its lead-in, and the two
    /// uncommon ways in together in the "Other Sign-In Options" pull-down; Back leads the footer and Continue, which
    /// signs in with the password, trails it.
    @Test func methodPageKeepsOneOrderOfSecondaryActions() {
        // Arrange
        let options = Self.everyMethod()

        // Act
        let page = SetupPages.page(for: .choosing(options, nil), context: Self.named)

        // Assert
        #expect(
            Self.kinds(page) == [
                "field:account", "field:password", "trailing:Forgot Password?", "or", "method:GitHub", "method:GitLab", "create:Create Account…",
                "options:Use a Sign-In Code…|Continue as Guest…",
            ])
        #expect(page.title == "Sign in to example.org")
        #expect(page.footer.leading?.action == .back)
        #expect(page.footer.trailing?.action == .signInWithPassword)
    }

    /// The divider is drawn only between the password fields and browser buttons: a server without the password method
    /// has neither fields, divider nor Continue, and a lone uncommon way in (sign-in codes on a v1.1 server, which offers
    /// no guests) is one link in the pull-down's place.
    @Test func methodPageDrawsTheDividerOnlyBetweenThePasswordAndBrowserButtons() {
        // Arrange
        let flows = LoginFlows(flows: [
            LoginFlow(type: .sso, identityProviders: [IdentityProvider(id: "github", name: UserText("GitHub"))]), LoginFlow(type: .token, getLoginToken: true),
        ])
        let options = SignInOptions(
            HomeserverProfile(baseURL: AuthFixtures.homeserver, identityServer: .none, versions: SupportedVersions(versions: ["v1.1"]), auth: .legacy(flows)))

        // Act
        let page = SetupPages.page(for: .choosing(options, nil), context: Self.named)

        // Assert
        #expect(Self.kinds(page) == ["method:GitHub", "option:Use a Sign-In Code…"])
        #expect(page.footer.trailing == nil)
    }

    /// matrix.org's `m.login.sso` flow carries `oauth_aware_preferred`: the page offers that flow alone, as one
    /// prominent "Continue with" button, with no password or account field, no Forgot Password?, no provider buttons, no
    /// uncommon ways in, and no Continue in the footer.
    @Test func methodPageHonoursOAuthAwarePreferred() throws {
        // Arrange
        let options = SignInOptions(try AuthFixtures.matrixOrgProfile())
        let context = SetupContext(serverName: "matrix.org")

        // Act
        let page = SetupPages.page(for: .choosing(options, nil), context: context)

        // Assert
        #expect(page.methods.first?.title == "Continue with matrix.org")
        #expect(page.methods.first?.style == .prominent)
        #expect(page.methods.first?.action == .continueWithOAuth)
        #expect(page.methods.dropFirst().allSatisfy { $0.action == .signInWithAnotherDevice })
        #expect(page.fields.isEmpty)
        #expect(!Self.kinds(page).contains { $0.hasPrefix("trailing:") || $0.hasPrefix("option") || $0 == "or" })
        #expect(page.footer.trailing == nil)
    }

    /// The kicker counts only the numbered pages the account gets: "Step n of 3" with other devices and no recovery,
    /// "of 2" with both, none with one page (no other devices and recovery, or a guest), and never on Done; Verify This
    /// Mac offers the recovery key only when the account has recovery.
    @Test func firstRunKickerCountsOnlyItsPages() {
        // Arrange
        let full = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: false)
        let recovered = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: true)
        let single = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: true)
        let guest = FirstRunPlan(user: "@p77w6be7nt:example.org", hasIdentityWithOtherDevices: true, hasRecovery: false, isGuest: true)

        // Act
        let fullKickers = full.steps.map { full.page($0).kicker }
        let recoveredKickers = recovered.steps.map { recovered.page($0).kicker }
        let singleKickers = single.steps.map { single.page($0).kicker }
        let guestSteps = guest.steps

        // Assert
        #expect(fullKickers == ["Step 1 of 3", "Step 2 of 3", "Step 3 of 3", "Step 3 of 3", nil])
        #expect(recoveredKickers == ["Step 1 of 2", "Step 2 of 2", "Step 2 of 2", nil])
        #expect(singleKickers == [nil, nil, nil])
        #expect(guestSteps == [.notify, .loginItems, .done])
        #expect(full.page(.verify).methods.map(\.title) == ["Use Another Device"])
        #expect(recovered.page(.verify).methods.map(\.title) == ["Use Another Device", "Use Recovery Key"])
    }

    /// Only what the user typed wrong is drawn in `inputError` (3.22.13, rubric 3.22.b): the wrong-password sentences,
    /// the refused sign-in code, the unmet password parts, the server's weak-password sentence and the passwords that
    /// differ; every server, network and limit notice is a grey weather line.
    @Test func inputErrorsOnlyForWhatWasTyped() throws {
        // Arrange
        let options = Self.everyMethod()
        var code = Self.named
        code.route = .signInCode
        var guest = Self.named
        guest.route = .guest
        let server = SetupServer(name: "example.org")
        let notices: [SignInNotice] = [
            .wrongCredentials, .wrongCredentialsForNumber(UserNameHint(entry: "12345", serverName: "example.org")), .phoneRegionNeeded, .signInCodeRejected,
            .accountDeactivated, .accountRestricted(.locked), .weakPassword, .methodNotOffered, .browserUnavailable, .browserFailed(code: 1), .callbackInvalid,
            .denied, .deviceMismatch, .codeExpired, .accountCreationNotOffered, .connection(.offline), .registrationAbandoned(.unsupported([])), .internalFault,
        ]
        let shortfall = try #require(PasswordShortfall([.digit]))
        let problems: [RegistrationProblem] = [
            .nameEmpty, .passwordEmpty, .passwordWeak(shortfall), .passwordsDiffer, .nameTaken, .nameInvalid, .connection(.offline), .failed(.weakPassword),
            .failed(.internalFault),
        ]

        // Act
        let methods = notices.filter { SetupPages.page(for: .choosing(options, $0), context: Self.named).marksInputError }
        let codes = notices.filter { SetupPages.page(for: .choosing(options, $0), context: code).marksInputError }
        let guests = notices.filter { SetupPages.page(for: .choosing(options, $0), context: guest).marksInputError }
        let accounts = problems.filter { SetupPages.createAccountPage(server: server, problem: $0, busy: false, context: Self.named).marksInputError }

        // Assert
        #expect(methods == [.wrongCredentials, .wrongCredentialsForNumber(UserNameHint(entry: "12345", serverName: "example.org"))])
        #expect(codes == [.signInCodeRejected])
        #expect(guests.isEmpty)
        #expect(accounts == [.passwordWeak(shortfall), .passwordsDiffer, .failed(.weakPassword)])
    }

    /// The window's frames (3.22.1): content 560 × 720 pt, transparent title bar, not resizable, zoom disabled; the
    /// footer's hairline 65 pt from the bottom with its buttons 20 pt from each edge, at least 96 pt wide and centred
    /// in the 64 pt bar; the 360 pt column centred horizontally and vertically (within 1 pt) between the title bar and
    /// the footer, with no scroll view; a page taller than its space scrolls, and the footer stays.
    @Test func setupWindowGeometry() throws {
        // Arrange
        let page = SetupPages.page(for: .choosing(Self.everyMethod(), nil), context: Self.named)
        let many = (0..<14).map { IdentityProvider(id: "idp\($0)", name: UserText("Provider \($0)")) }
        let tall = SetupPages.page(
            for: .choosing(SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .sso, identityProviders: many)])), nil), context: Self.named)

        // Act
        let controller = SetupWindowController(page: page, appIcon: nil)
        let window = try #require(controller.window)
        let view = controller.pageView
        view.layoutSubtreeIfNeeded()
        let space = 720 - SetupPageView.titleBarHeight - 65
        let fitted = (column: view.column.frame, scrolls: view.scrollView != nil, height: view.columnHeight)
        let leading = try #require(view.leadingButton?.frame)
        let trailing = try #require(view.trailingButton?.frame)
        let tallController = SetupWindowController(page: tall, appIcon: nil)
        tallController.pageView.layoutSubtreeIfNeeded()

        // Assert
        #expect(view.frame.size == NSSize(width: 560, height: 720))
        #expect(!window.styleMask.contains(.resizable) && window.styleMask.contains(.fullSizeContentView))
        #expect(window.titlebarAppearsTransparent && window.titleVisibility == .hidden)
        #expect(window.standardWindowButton(.zoomButton)?.isEnabled != true)
        #expect(view.footerLine.frame == CGRect(x: 0, y: 655, width: 560, height: 1))
        #expect(leading.minX == 20 && leading.width >= 96 && abs(leading.midY - 688) < 0.5)
        #expect(trailing.maxX == 540 && trailing.width >= 96 && abs(trailing.midY - 688) < 0.5)
        #expect(!fitted.scrolls)
        #expect(abs((fitted.column.minY - SetupPageView.titleBarHeight) - (space - fitted.height) / 2) <= 1)
        #expect(view.column.subviews.allSatisfy { $0.frame.minX >= 100 && $0.frame.maxX <= 460 })
        #expect(tallController.pageView.scrollView != nil)
        #expect(tallController.pageView.footerLine.frame.minY == 655)
    }
}
