import AppKit
import FabricComponents
import FabricAPI
import FabricCore
import FabricPresentation
import Testing

@testable import FabricAccount
@testable import FabricUI

/// The setup window's pages (DESIGN 3.22, 3.23) as `SetupPages` and `FirstRunPlan` work them out from the sign-in
/// options and state, and the window's geometry as `SetupWindowController` lays a page out.
@MainActor
struct SetupPagesTests {
    /// The context of a method page reached from step 1 with a server address.
    nonisolated static let named = SetupContext(serverName: "example.org", values: [.server: "example.org"])

    /// A legacy server with every method: the password (with its reset), two identity providers and sign-in codes,
    /// its registration probe answered with an offer.
    nonisolated static func everyMethod() -> SignInOptions {
        SignInOptions(
            AuthFixtures.legacyProfile([
                LoginFlow(type: .password),
                LoginFlow(type: .sso, identityProviders: [IdentityProvider(id: "github", name: UserText("GitHub")), IdentityProvider(id: "gitlab", name: UserText("GitLab"))]),
                LoginFlow(type: .token, getLoginToken: true),
            ])
        ).applying(registration: .offered(RegistrationOffer(flows: [])), gaveUp: false)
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

    /// The method page of a server with every method keeps 3.22.5's one order, Slack's "Sign in to Slack"
    /// (`preferences/072`): the providers, the "or" divider, the account and password fields, Forgot password? under
    /// them, Create Account… with its lead-in, and the two uncommon ways in together in the "Other Sign-In Options"
    /// pull-down; Back leads the footer and Continue, which signs in with the password, trails it.
    @Test func methodPageKeepsOneOrderOfSecondaryActions() {
        // Arrange
        let options = Self.everyMethod()

        // Act
        let page = SetupPages.page(for: .choosing(options, nil), context: Self.named)

        // Assert
        #expect(
            Self.kinds(page) == [
                "method:GitHub", "method:GitLab", "or", "field:account", "field:password", "trailing:Forgot password?", "create:Create Account…",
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
        #expect(fullKickers == ["Step 1 of 4", "Step 2 of 4", "Step 3 of 4", "Step 4 of 4", nil])
        #expect(recoveredKickers == ["Step 1 of 3", "Step 2 of 3", "Step 3 of 3", nil])
        #expect(singleKickers == ["Step 1 of 2", "Step 2 of 2", nil])
        #expect(guestSteps == [.notify, .loginItems, .done])
        #expect(full.page(.verify).methods.map(\.title) == ["Use Another Device"])
        #expect(recovered.page(.verify).methods.map(\.title) == ["Use Another Device", "Use Recovery Key"])
    }

    /// Only what the user typed wrong is drawn in `inputError` (3.22.13, rubric 3.22.b): the wrong-password sentences,
    /// the refused sign-in code, an empty user name or password, the unmet password parts, the server's weak-password
    /// sentence and the passwords that differ; every server, network and limit notice is a grey weather line.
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
            .declined, .refusedByServer(.invalidScope), .authorizationServerTrouble, .answerNotForThisSignIn, .browserSignInExpired, .deviceMismatch,
            .codeExpired, .accountCreationNotOffered, .connection(.offline), .registrationAbandoned(.unsupported([])), .internalFault,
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
        #expect(accounts == [.nameEmpty, .passwordEmpty, .passwordWeak(shortfall), .passwordsDiffer, .failed(.weakPassword)])
    }

    /// The window's frames (3.22.1) with Slack's sign-in page in it (`states/001`, `states/002`): content 1280 × 800 pt,
    /// transparent title bar, not resizable, zoom disabled, no footer bar; the 400 pt column centred horizontally and
    /// running down from the page's top as Slack's does, its header centred 50 pt down below the title bar and its
    /// title's line starting 90 pt down, with no scroll view, the title free to run wider than the column; the "OR"
    /// divider's hairline 35 pt under the last provider and 35 pt over the account label (`preferences/072`); the primary
    /// the column's width and 44 pt tall, 20 pt under the password's Forgot password?, and Back centred at the column's
    /// foot; a page taller than its space scrolls.
    @Test func setupWindowGeometry() throws {
        // Arrange
        let page = SetupPages.page(for: .choosing(Self.everyMethod(), nil), context: Self.named)
        let many = (0..<14).map { IdentityProvider(id: "idp\($0)", name: UserText("Provider \($0)")) }
        let tall = SetupPages.page(
            for: .choosing(SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .sso, identityProviders: many)])), nil), context: Self.named)

        // Act
        let controller = SetupWindowController(page: page, appIcon: nil, options: .fixed(.standard))
        let window = try #require(controller.window)
        let view = controller.pageView
        view.layoutSubtreeIfNeeded()
        let fitted = (column: view.column.frame, scrolls: view.scrollView != nil)
        let header = try #require(view.column.subviews.first { $0 is SetupTileView }).frame
        let primary = try #require(view.trailingButton).frame
        let leading = try #require(view.leadingButton).frame
        let forgot = try #require(view.column.subviews.first { ($0 as? NSButton)?.title == SetupCopy.forgotPassword }).frame
        let divider = try #require(view.column.subviews.first { ($0 as? SetupLabel)?.stringValue == SetupCopy.or.uppercased() }).frame
        let lastProvider = try #require(view.column.subviews.compactMap { $0 as? SetupMethodButton }.map(\.frame).max { $0.minY < $1.minY })
        let account = try #require(view.box(of: .account)).boxFrame
        let accountHint = view.field(.account)?.placeholderAttributedString?.string
        let passwordHint = view.field(.password)?.placeholderAttributedString?.string
        let accountLabel = try #require(view.column.subviews.first { ($0 as? SetupLabel)?.stringValue == SetupCopy.accountPlaceholder }).frame
        let title = try #require(view.column.subviews.first { ($0 as? SetupLabel)?.stringValue == page.title })
        let tallController = SetupWindowController(page: tall, appIcon: nil, options: .fixed(.standard))
        tallController.pageView.layoutSubtreeIfNeeded()

        // Assert
        #expect(view.frame.size == NSSize(width: 1280, height: 800))
        #expect(!window.styleMask.contains(.resizable) && window.styleMask.contains(.fullSizeContentView))
        #expect(window.titlebarAppearsTransparent && window.titleVisibility == .hidden)
        #expect(window.standardWindowButton(.zoomButton)?.isEnabled != true)
        #expect(view.rowWidth == 400)
        #expect(primary == CGRect(x: 440, y: forgot.maxY + 20, width: 400, height: 44))
        #expect(divider.midY.rounded() - lastProvider.maxY == 35 && accountLabel.minY - divider.midY.rounded() == 35)
        #expect(account.minY == accountLabel.maxY)
        #expect(accountHint == "" && passwordHint == "")
        #expect(lastProvider.maxY < divider.minY && divider.maxY < account.minY && account.maxY < primary.minY)
        #expect(abs(leading.midX - 640) <= 0.5)
        #expect(!fitted.scrolls)
        #expect(fitted.column.minY == 0)
        #expect(header.midY == 50 && header.height == 30, "\(header)")
        #expect(title.frame.minY == 90, "\(title.frame)")
        #expect(view.column.subviews.filter { $0 !== title }.map { ($0 as? SetupFieldBox)?.boxFrame ?? $0.frame }.allSatisfy { $0.minX >= 440 && $0.maxX <= 840 })
        #expect(title.frame.minX >= 340 && title.frame.maxX <= 940)
        #expect(tallController.pageView.scrollView != nil)
    }

    /// A field's box (3.22.2, 3.22.13) is Slack's 46 pt bordered box (`states/002`: edge rows 326 and 417 at 2x): at rest
    /// its edge is `controlEdge` with no halo; being edited, Slack's blue `link` edge with a halo of it at 30 percent;
    /// under a refusal of what was typed into it, Slack's error edge `inputErrorEdge` (#CE365C) with a halo of it at 52
    /// percent (#E598AB on white, `states/030`).
    @Test func fieldBoxDrawsEachLookInItsColour() throws {
        // Arrange
        let options = SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .password)]))
        let typed = SetupContext(serverName: "example.org", values: [.server: "example.org", .account: "noor", .password: "secret"])
        let refused = SetupPages.page(for: .choosing(options, .wrongCredentials), context: typed)
        let view = SetupPageView(page: refused, appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        window.appearance = NSAppearance(named: .aqua)
        let account = try #require(view.field(.account))

        // Act
        window.makeFirstResponder(account)
        let password = try #require(view.box(of: .password))
        let edited = try #require(view.box(of: .account))
        let looks = (refused: password.look, edited: edited.look)
        let refusedColours = (edge: password.edgeColour, halo: password.haloColour)
        let editedColours = (edge: edited.edgeColour, halo: edited.haloColour)
        window.makeFirstResponder(nil)
        let rest = (look: edited.look, edge: edited.edgeColour, halo: edited.haloColour)

        // Assert
        let light = DesignAppearance.light
        let error = FabricColor.resolved(.inputErrorEdge, in: light).color
        let link = FabricColor.resolved(.link, in: light).color
        #expect(looks.refused == .refused && looks.edited == .focused && rest.look == .rest)
        #expect(Self.near(Self.hex(refusedColours.edge), 0xCE365C), "\(refusedColours)")
        #expect(Self.same(refusedColours.edge, error) && Self.same(refusedColours.halo, error.withAlphaComponent(0.52)), "\(refusedColours)")
        #expect(Self.same(editedColours.edge, link) && Self.same(editedColours.halo, link.withAlphaComponent(0.3)), "\(editedColours)")
        #expect(Self.same(rest.edge, FabricColor.resolved(.controlEdge, in: light).color) && rest.halo == nil, "\(rest)")
        #expect(password.boxFrame.height == 46 && edited.boxFrame.height == 46)
        window.close()
    }

    /// The first run of `string` with its AppKit attributes.
    static func firstRun(of string: NSAttributedString) -> AttributedString.Runs.Run? {
        (try? AttributedString(string, including: \.appKit))?.runs.first
    }

    /// `colour` as 0xRRGGBB in sRGB, its alpha ignored; 0 for none.
    static func hex(_ colour: CGColor?) -> Int {
        guard let colour, let drawn = NSColor(cgColor: colour)?.usingColorSpace(.sRGB) else {
            return 0
        }
        return [drawn.redComponent, drawn.greenComponent, drawn.blueComponent].reduce(0) { ($0 << 8) | Int(($1 * 255).rounded()) }
    }

    /// A refusal under a field is Slack's field error line (`states/030` at 2x): the sentence in 13 pt Lato in
    /// `inputError` (#B02B46 in light), its ink 17 pt in from the box's leading edge, with the outline triangle in the
    /// same colour before it, its ink (the glyph's whole frame) 1.5 pt in.
    @Test func refusalIsSlacksFieldErrorLine() throws {
        // Arrange
        let options = SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .password)]))
        let typed = SetupContext(serverName: "example.org", values: [.server: "example.org", .account: "noor", .password: "secret"])
        let refused = SetupPages.page(for: .choosing(options, .wrongCredentials), context: typed)
        let view = SetupPageView(page: refused, appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        window.appearance = NSAppearance(named: .aqua)

        // Act
        view.layoutSubtreeIfNeeded()
        let box = try #require(view.box(of: .password)).boxFrame
        let sentence = try #require(refused.notice?.sentence)
        let (label, triangle) = try Self.warning(in: view.column, sentence: sentence)
        let notice = try #require(view.column.subviews.compactMap { $0 as? InlineNoticeView }.first { $0.sentence === label })
        let labelFrame = view.column.convert(label.frame, from: notice)
        let font = try #require(Self.firstRun(of: label.attributedStringValue)?[AttributeScopes.AppKitAttributes.FontAttribute.self])
        let ink = Self.firstRun(of: label.attributedStringValue)?[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self]
        var lightInk: CGColor?
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance { lightInk = ink?.cgColor }
        let glyph = view.column.convert(triangle.frame, from: notice)

        // Assert
        #expect(font.pointSize == 13 && font.familyName == "Lato", "\(font)")
        #expect(Self.near(Self.hex(lightInk), 0xB02B46), "\(String(describing: ink))")
        #expect(abs(labelFrame.minX + label.textInset - (box.minX + 17)) <= 0.5, "the sentence starts \(labelFrame.minX + label.textInset - box.minX) pt in")
        #expect(abs(glyph.minX - (box.minX + 1.5)) <= 0.5, "\(glyph) beside \(box)")
        #expect(glyph.maxX <= box.minX + 16, "\(glyph) beside \(box)")
        window.close()
    }

    /// The Create Account user name's suffix is Slack's (`states/004`): drawn in Bold straight after the placeholder
    /// while the field is empty, and straight after what was typed once the user types, so it moves with the text.
    @Test func userNameSuffixFollowsWhatWasTyped() throws {
        // Arrange
        let page = SetupPages.createAccountPage(server: SetupServer(name: "example.org"), problem: nil, busy: false, context: Self.named)
        let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        let box = try #require(view.box(of: .userName))
        let field = box.field
        let inset = SetupFieldBox.fieldTextInset(field)
        let font = try #require(field.font)

        // Act
        view.layoutSubtreeIfNeeded()
        let empty = try #require(box.suffixLabel)
        let emptyInk = empty.frame.minX + empty.textInset
        let placeholderEnd = field.frame.minX + inset + (field.placeholderAttributedString?.size().width ?? 0)
        view.apply([.userName: "noor"])
        view.layoutSubtreeIfNeeded()
        let typedInk = empty.frame.minX + empty.textInset
        let textEnd = field.frame.minX + inset + NSAttributedString(string: "noor", attributes: [.font: font]).size().width
        let suffixFont = Self.firstRun(of: empty.attributedStringValue)?[AttributeScopes.AppKitAttributes.FontAttribute.self]

        // Assert
        #expect(empty.stringValue == ":example.org")
        #expect(abs(emptyInk - placeholderEnd) <= 1, "the suffix starts \(emptyInk), the placeholder ends \(placeholderEnd)")
        #expect(abs(typedInk - textEnd) <= 1, "the suffix starts \(typedInk), the typed text ends \(textEnd)")
        #expect(typedInk < emptyInk - 20)
        #expect(suffixFont.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true)
        window.close()
    }

    /// The region pop-up is drawn as Slack's select (`preferences/007`, `preferences/010`): a field's 46 pt box at the
    /// column's width with the field's edge, holding a borderless pop-up with no arrows of its own whose title starts where
    /// a field's text does, and Slack's chevron at the box's trailing end.
    @Test func regionPopUpIsSlacksSelect() throws {
        // Arrange
        var context = Self.named
        context.values[.account] = "07700 900123"
        context.region = PhoneRegion(code: "GB")
        let page = SetupPages.page(for: .choosing(Self.everyMethod(), nil), context: context)
        let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        window.appearance = NSAppearance(named: .aqua)

        // Act
        view.layoutSubtreeIfNeeded()
        let select = try #require(view.column.subviews.lazy.compactMap { $0 as? SetupSelectBox }.first)
        let account = try #require(view.box(of: .account))
        let chevron = select.convert(select.chevron.frame, to: view.column)
        let popUp = select.popUp
        let titleStart = select.convert(popUp.frame, to: view.column).minX + SetupSelectCell.titleInset

        // Assert
        #expect(select.boxFrame.size == CGSize(width: 400, height: 46) && select.boxFrame.minX == account.boxFrame.minX, "\(select.boxFrame)")
        #expect(!popUp.isBordered && (popUp.cell as? NSPopUpButtonCell)?.arrowPosition == .noArrow)
        #expect(popUp.titleOfSelectedItem == Locale.current.localizedString(forRegionCode: "GB"))
        #expect(abs(chevron.maxX - (select.boxFrame.maxX - SetupSelectBox.chevronInset)) <= 0.5 && chevron.minY > select.boxFrame.minY && chevron.maxY < select.boxFrame.maxY, "\(chevron)")
        #expect(abs(titleStart - (account.boxFrame.minX + SetupFieldBox.textInset)) <= 0.5, "\(titleStart)")
        #expect(Self.same(select.edgeColour, FabricColor.resolved(.controlEdge, in: .light).color))
        window.close()
    }

    /// "Sign out of your other devices" is Slack's checkbox (`states/030`): its title in 15 pt Lato beside a 13 pt
    /// square, the square centred on the title's capitals, ticked while on; clicking it asks for the toggle.
    @Test func signOutOthersIsSlacksCheckbox() throws {
        // Arrange
        let hosts = ValidationHosts(homeserver: try HomeserverURL(validating: "https://example.org"), identityServer: nil, issuer: nil)
        let session = PasswordResetSession(
            contact: .email("noor@example.org"), validation: ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: nil), hosts: hosts,
            interactiveSession: nil)
        let page = SetupResetPages.page(
            .choosingPassword(session, nil), media: .email, server: SetupServer(name: "example.org"), context: Self.named, mismatch: false)
        let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        var actions: [SetupAction] = []
        view.onAction = { actions.append($0) }

        // Act
        view.layoutSubtreeIfNeeded()
        let box = try #require(view.column.subviews.lazy.compactMap { $0 as? SetupCheckboxButton }.first)
        let font = try #require(Self.firstRun(of: box.attributedTitle)?[AttributeScopes.AppKitAttributes.FontAttribute.self])
        let capsMiddle = box.baseline - font.capHeight / 2
        box.performClick(nil)

        // Assert
        #expect(box.title == SetupCopy.signOutOthers)
        #expect(font.familyName == "Lato" && font.pointSize == 15, "\(font)")
        #expect(box.squareRect.size == CGSize(width: 13, height: 13))
        #expect(abs(box.squareRect.midY - capsMiddle) <= 0.5, "\(box.squareRect) against capitals at \(capsMiddle)")
        #expect(actions == [.toggleSignOutOthers])
        window.close()
    }

    /// First run's pages are Slack's onboarding step (`states/012`, gallery `02-desktop-onboarding/05`): no header mark;
    /// the kicker, title and lead at the column's leading edge 77 pt in, left-aligned, the title's line 120 pt down and
    /// the kicker 28 pt over it; the primary 200 pt wide at the leading edge with the skip on the same row after it; the
    /// verification methods on that row as Slack's outlined step buttons.
    @Test func firstRunPagesAreSlacksOnboardingSteps() throws {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: true)
        var problems: [String] = []

        // Act
        for step in plan.steps {
            let page = plan.page(step, recoveryKey: "EsTj 3yST y93F SLpB")
            let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
            let window = SetupFlowHarness.window(showing: view)
            view.layoutSubtreeIfNeeded()
            let labels = view.column.subviews.compactMap { $0 as? SetupLabel }
            let title = labels.first { $0.stringValue == page.title }
            if page.header != .none || view.column.subviews.contains(where: { $0 is SetupTileView || $0 is AvatarView }) {
                problems.append("\(step): a header")
            }
            for label in labels where [page.title, page.kicker, page.body?.words].contains(label.stringValue) {
                let alignment = Self.firstRun(of: label.attributedStringValue)?[AttributeScopes.AppKitAttributes.ParagraphStyleAttribute.self]?.alignment
                if label.frame.minX != 77 || alignment != .left {
                    problems.append("\(step): \(label.stringValue) at \(label.frame.minX), \(String(describing: alignment))")
                }
            }
            if title?.frame.minY != 120 {
                problems.append("\(step): title at \(String(describing: title?.frame))")
            }
            if let kicker = page.kicker, let label = labels.first(where: { $0.stringValue == kicker }), let title, title.frame.minY - label.frame.maxY != 28 {
                problems.append("\(step): kicker \(label.frame) over \(title.frame)")
            }
            let primary = view.trailingButton?.frame
            let skip = view.leadingButton?.frame
            let methods = view.column.subviews.compactMap { $0 as? SetupMethodButton }.map(\.frame)
            if let primary, primary.minX != 77 || primary.width < 200 || primary.height != 44 {
                problems.append("\(step): primary \(primary)")
            }
            let row = [primary].compactMap { $0 } + methods
            if let skip, let first = row.first, abs(skip.midY - first.midY) > 0.5 || skip.minX <= (row.last?.maxX ?? 0) {
                problems.append("\(step): skip \(skip) beside \(row)")
            }
            if let first = row.first, first.minX != 77 {
                problems.append("\(step): the row starts at \(first.minX)")
            }
            if methods.contains(where: { $0.width >= 400 || abs($0.midY - (row.first?.midY ?? 0)) > 0.5 }) {
                problems.append("\(step): methods \(methods)")
            }
            window.close()
        }

        // Assert
        #expect(problems.isEmpty, "\(problems)")
        #expect(plan.page(.verify).methods.count == 2)
    }

    /// Whether `colour` is `expected` in sRGB, within rounding.
    static func same(_ colour: CGColor?, _ expected: NSColor) -> Bool {
        guard let colour, let drawn = NSColor(cgColor: colour)?.usingColorSpace(.sRGB), let wanted = expected.usingColorSpace(.sRGB) else {
            return false
        }
        return [drawn.redComponent - wanted.redComponent, drawn.greenComponent - wanted.greenComponent, drawn.blueComponent - wanted.blueComponent,
            drawn.alphaComponent - wanted.alphaComponent].allSatisfy { abs($0) < 0.01 }
    }

    /// The primary (3.22.1) is Slack's sign-in button: #4A154B with a white title; while it cannot be pressed, Slack's
    /// disabled button (gallery `02-desktop-onboarding/04`), #DDDDDD under a dark #454245 title, not AppKit's dimmed
    /// title. Drawn at 2x and read pixel by pixel.
    @Test func primaryIsSlacksButtonEnabledAndDisabled() throws {
        // Arrange
        let enabled = SetupPrimaryButton(title: SetupCopy.continueButton, contrast: .standard)
        let disabled = SetupPrimaryButton(title: SetupCopy.continueButton, contrast: .standard)
        disabled.isEnabled = false

        // Act
        let on = try Self.pixels(of: enabled)
        let off = try Self.pixels(of: disabled)

        // Assert
        #expect(Self.near(on.fill, 0x4A154B), "\(String(on.fill, radix: 16))")
        #expect(on.lightest > 0xF0, "the enabled title's lightest channel is \(on.lightest)")
        #expect(Self.near(off.fill, 0xDDDDDD), "\(String(off.fill, radix: 16))")
        #expect(off.darkest < 0x50, "the disabled title's darkest channel is \(off.darkest), AppKit's dimmed grey")
    }

    /// Whether two colours are within 2 of each other in every channel.
    static func near(_ colour: Int, _ expected: Int) -> Bool {
        [16, 8, 0].allSatisfy { abs((colour >> $0) & 0xFF - (expected >> $0) & 0xFF) <= 2 }
    }

    /// `button` drawn light in a window, in sRGB: the colour 8 pt in from its leading edge on its middle row, and the
    /// darkest and lightest channel over its title's middle (the middle 260 pt, the middle 20 pt of the height).
    static func pixels(of button: NSButton) throws -> (fill: Int, darkest: Int, lightest: Int) {
        let window = SetupFlowHarness.window(showing: NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 44)))
        window.appearance = NSAppearance(named: .aqua)
        button.frame = NSRect(x: 0, y: 0, width: 400, height: 44)
        window.contentView?.addSubview(button)
        let cached = try #require(button.bitmapImageRepForCachingDisplay(in: button.bounds))
        button.cacheDisplay(in: button.bounds, to: cached)
        window.close()
        let bitmap = try #require(cached.converting(to: .sRGB, renderingIntent: .default))
        let scale = CGFloat(bitmap.pixelsWide) / button.bounds.width
        func rgb(_ x: CGFloat, _ y: CGFloat) -> [Int] {
            let colour = bitmap.colorAt(x: Int(x * scale), y: Int(y * scale)) ?? .clear
            return [colour.redComponent, colour.greenComponent, colour.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        let fill = rgb(8, 22)
        var darkest = 255
        var lightest = 0
        for x in stride(from: CGFloat(70), to: 330, by: 1 / scale) {
            for y in stride(from: CGFloat(12), to: 32, by: 1 / scale) {
                let channels = rgb(x, y)
                darkest = min(darkest, channels.max() ?? 255)
                lightest = max(lightest, channels.min() ?? 0)
            }
        }
        return ((fill[0] << 16) | (fill[1] << 8) | fill[2], darkest, lightest)
    }

    /// A page taller than the window (3.22.1), as the method page in the main window at its least size, 760 × 480 pt,
    /// scrolls and opens at its top, its header and title whole under the title bar, also after the window shrank to
    /// that size from its default.
    @Test func overflowingPageOpensAtItsTop() throws {
        // Arrange
        let options = Self.everyMethod()
        var context = Self.named
        context.values[.account] = "07700 900123"
        context.values[.password] = "x"
        context.region = PhoneRegion(code: "GB")
        let page = SetupPages.page(for: .choosing(options, nil), context: context)
        let controller = SetupWindowController(page: page, appIcon: nil, options: .fixed(.standard))
        controller.pageView.apply(context.values)
        let window = try #require(controller.window)
        controller.pageView.layoutSubtreeIfNeeded()

        // Act
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 760, height: 480)), display: false)
        controller.pageView.layoutSubtreeIfNeeded()
        let view = controller.pageView
        let scroll = view.scrollView
        let title = try #require(view.column.subviews.first { ($0 as? SetupLabel)?.stringValue == page.title })
        let titleOnPage = view.convert(title.bounds, from: title)
        let header = try #require(view.column.subviews.first { $0 is SetupTileView })
        let headerOnPage = view.convert(header.bounds, from: header)

        // Assert
        #expect(scroll != nil, "the page did not overflow the window")
        #expect(scroll?.contentView.bounds.origin.y == 0, "the page opened scrolled by \(scroll?.contentView.bounds.origin.y ?? 0) pt")
        #expect(headerOnPage.midY == SetupPageView.headerCentre, "\(headerOnPage)")
        #expect(titleOnPage.minY == SetupPageView.titleTop, "\(titleOnPage)")
        window.close()
    }

    /// The "sign in with another device" page shows the address where the code is typed (audit once-and-order-4, B-10;
    /// RFC 8628 3.3): under the code, "Or enter the code at" the `verification_uri`, for a signed-in device without a
    /// camera; and VoiceOver's label of the picture names that address too. The picture still carries the complete URI.
    @Test func theDeviceGrantPageShowsWhereTheCodeIsTyped() throws {
        // Arrange
        let grant = DeviceGrantPrompt(
            DeviceAuthorizationResponse(
                deviceCode: DeviceCode("device"), userCode: "482913", verificationURI: "https://auth.example.org/device",
                verificationURIComplete: "https://auth.example.org/device?user_code=482913", expiresIn: 600))

        // Act
        let page = SetupPages.page(for: .showingDeviceGrant(Self.everyMethod(), grant), context: Self.named)
        let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
        view.frame = NSRect(x: 0, y: 0, width: 560, height: 480)
        view.layoutSubtreeIfNeeded()
        let button = try #require(view.keyViewOrder.compactMap { $0 as? NSButton }.first { $0.title == "Show QR Code" })
        button.performClick(nil)
        view.layoutSubtreeIfNeeded()
        let plate = try #require(Self.descendants(of: view).compactMap { $0 as? DeviceGrantCodeView }.first)
        let visible = view.viewport.map { $0.convert($0.contentView.frame, to: view) } ?? view.bounds
        let picture = plate.convert(plate.bounds, to: view)

        // Assert
        #expect(Self.kinds(page) == ["code", "line:Or enter the code at https://auth.example.org/device", "qr", "notice:\(SetupCopy.waiting)"])
        guard case .qrCode(let payload, let address) = page.parts[2] else {
            Issue.record("the disclosure does not follow the manual entry instructions")
            return
        }
        #expect(payload == "https://auth.example.org/device?user_code=482913")
        #expect(address == "https://auth.example.org/device")
        #expect(plate.code.accessibilityLabel()?.contains("https://auth.example.org/device") == true)
        #expect(picture.width == QRCodeMetrics.deviceGrantSide && picture.height == picture.width)
        #expect(visible.insetBy(dx: -1, dy: -1).contains(picture))
        #expect(button.title == "Hide QR Code")
    }

    /// The page fits its column wherever Fabric shows it: the setup window's 560 pt and the main window from its least
    /// 760 pt (the page covers the window while no account is signed in). The column keeps its 400 pt; every view of the
    /// column (fields, the region pop-up, method buttons, Create Account… with its lead-in, a weather line with Try
    /// Again, the callout with its buttons, the QR code) stays inside the page; every method button draws its image and
    /// title on one line 12 pt clear of its edges, "Sign In with Another Device…" and "Continue with
    /// matrix.example.org" the longest; no title breaks a word or loses a line ("Sign in to matrix.example.org"); and
    /// every field's placeholder ("Matrix ID, Email or Phone Number", "@you:example.org or example.org") fits its field
    /// whole.
    @Test func pagesFitTheirColumn() throws {
        // Arrange
        var context = Self.named
        context.values[.account] = "07700 900123"
        context.retry = .signInWithPassword
        let grant = DeviceGrantPrompt(
            DeviceAuthorizationResponse(
                deviceCode: DeviceCode("device"), userCode: "482913", verificationURI: "https://auth.example.org/device", verificationURIComplete: nil,
                expiresIn: 600))
        let longName = SetupContext(serverName: "matrix.example.org", values: [.server: "matrix.example.org"])
        let oauth = SignInOptions(try AuthFixtures.oauthProfile(createsAccounts: true, deviceGrant: true, legacy: [LoginFlow(type: .password)]))
        let pages = [
            ("step1", SetupPages.page(for: .askingServer(nil), context: SetupContext())),
            ("oauth", SetupPages.page(for: .choosing(oauth, nil), context: longName)),
            ("methods", SetupPages.page(for: .choosing(Self.everyMethod(), .connection(.offline)), context: context)),
            ("callout", SetupPages.page(for: .confirmingServer(.wellKnownUnavailable(.serverUnavailable(status: 503))), context: Self.named)),
            ("grant", SetupPages.page(for: .showingDeviceGrant(Self.everyMethod(), grant), context: Self.named)),
            ("create", SetupPages.createAccountPage(server: SetupServer(name: "matrix.example.org"), problem: nil, busy: false, context: longName)),
        ]
        var outside: [String] = []
        var unfitted: [String] = []
        var placeholders: [String] = []
        var widths: [CGFloat: CGFloat] = [:]

        // Act
        for width in [CGFloat(560), 760] {
            for (name, page) in pages {
                let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
                view.frame = NSRect(x: 0, y: 0, width: width, height: 720)
                view.layoutSubtreeIfNeeded()
                widths[width] = view.rowWidth
                let placed = Self.descendants(of: view.column).map { (type(of: $0), view.column.convert($0.frame, to: view)) }
                for (kind, frame) in placed where frame.minX < -0.5 || frame.maxX > width + 0.5 {
                    outside.append("\(name) at \(width): \(kind) \(frame)")
                }
                unfitted += Self.unfittedLabels(in: view, oneLine: true).map { "\(name) at \(width): \($0)" }
                placeholders += Self.unfittedPlaceholders(in: view).map { "\(name) at \(width): \($0)" }
            }
        }

        // Assert
        #expect(outside.isEmpty, "\(outside)")
        #expect(unfitted.isEmpty, "\(unfitted)")
        #expect(placeholders.isEmpty, "\(placeholders)")
        #expect(widths == [560: 400, 760: 400])
    }

    /// The fields of `view`'s page whose placeholder, as the field draws it (its cell keeps 2 pt beside the text), is
    /// wider than the field.
    static func unfittedPlaceholders(in view: SetupPageView) -> [String] {
        boxes(in: view.column).compactMap { box in
            let field = box.field
            guard let placeholder = field.placeholderAttributedString else {
                return "a field with no placeholder"
            }
            let needed = placeholder.size().width.rounded(.up) + 2 * TextFieldPadding.horizontal
            return needed > field.frame.width + 0.5 ? "\(placeholder.string) needs \(needed) of \(field.frame.width)" : nil
        }
    }

    /// Every field box below `view`.
    static func boxes(in view: NSView) -> [SetupFieldBox] {
        view.subviews.flatMap { child in (child as? SetupFieldBox).map { [$0] } ?? boxes(in: child) }
    }

    /// The labels of `view`'s page that do not fit, measured from what each draws: a method button whose image and title
    /// take more than its width less 12 pt on each side on one line (or, where `oneLine` is false, whose wrapped title
    /// is not held by its height or still has its image), and a title with a word wider than its label draws (the
    /// label's cell pads the text) or more lines than its height shows.
    static func unfittedLabels(in view: SetupPageView, oneLine: Bool) -> [String] {
        var unfitted: [String] = []
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        for button in descendants(of: view.column).compactMap({ $0 as? SetupMethodButton }) {
            let room = button.frame.width - 2 * SetupMethodButton.inset
            let content = button.attributedTitle.size().width + (button.image?.size.width ?? 0)
            if content <= room + 0.5, button.frame.height == SetupMethodButton.height {
                continue
            }
            let lines = button.attributedTitle.boundingRect(with: NSSize(width: room, height: .greatestFiniteMagnitude), options: options).height
            if oneLine || button.image != nil || lines + 2 * SetupMethodButton.wrappedPadding > button.frame.height {
                unfitted.append("\(button.method.title) takes \(content) of \(room) in \(button.frame.size)")
            }
        }
        for label in descendants(of: view.column).compactMap({ $0 as? SetupLabel }) where label.stringValue == view.page.title {
            let text = label.attributedStringValue
            let words = text.string.split(separator: " ").map { word in
                SetupLabel(text.attributedSubstring(from: (text.string as NSString).range(of: String(word))), lines: 1).fittingWidth
            }
            let height = SetupLabel(text).height(forWidth: label.frame.width)
            if (words.max() ?? 0) > label.frame.width || height > label.frame.height + 0.5 {
                unfitted.append("title \(text.string) of \(words.max() ?? 0) wide, \(height) high in \(label.frame.size)")
            }
        }
        return unfitted
    }

    /// Every view below `view`, controls counted whole.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { child in [child] + (child is NSControl ? [] : descendants(of: child)) }
    }

    /// The warning sentence and its triangle in the setup column: the shared inline notice (`InlineNoticeView`) that
    /// carries `sentence`. Both lie in the notice's coordinates.
    static func warning(in column: NSView, sentence: String) throws -> (SetupLabel, NSImageView) {
        let notice = try #require(column.subviews.compactMap { $0 as? InlineNoticeView }.first { $0.sentence.stringValue == sentence })
        return (try #require(notice.sentence as? SetupLabel), notice.glyph)
    }

    /// VoiceOver reads each field's placeholder and the region pop-up's "Country or Region" (3.22.2): no field or pop-up
    /// of the method page, step 1, Create Account or the reset is unlabelled.
    @Test func fieldsAndTheRegionPopUpReadTheirLabels() throws {
        // Arrange
        var context = Self.named
        context.values[.account] = "07700 900123"
        let pages = [
            SetupPages.page(for: .askingServer(nil), context: SetupContext()),
            SetupPages.page(for: .choosing(Self.everyMethod(), nil), context: context),
            SetupPages.createAccountPage(server: SetupServer(name: "example.org"), problem: nil, busy: false, context: Self.named),
        ]
        var unlabelled: [String] = []
        var labels: [String] = []

        // Act
        for page in pages {
            let controller = SetupWindowController(page: page, appIcon: nil, options: .fixed(.standard))
            controller.pageView.layoutSubtreeIfNeeded()
            let report = AccessibilityAudit.audit(controller.pageView)
            unlabelled += report.findings.compactMap { finding in
                guard case .missingLabel(let path, let role) = finding,
                      !path.contains(where: { $0.hasPrefix("NSAccessibilityScrollerPart") })
                else { return nil }
                return "\(role) at \(path.joined(separator: " > "))"
            }
            labels += report.elements.filter { $0.role == .textField || $0.role == .popUpButton }.map(\.label)
        }

        // Assert
        #expect(unlabelled.isEmpty, "\(unlabelled)")
        #expect(
            Set(labels).isSuperset(of: [
                SetupCopy.serverPlaceholder, SetupCopy.accountPlaceholder, SetupCopy.passwordPlaceholder, SetupCopy.regionLabel,
                SetupCopy.userNamePlaceholder, SetupCopy.verifyPasswordPlaceholder,
            ]), "\(labels)")
    }

    /// When the registration probe gave up, "example.org didn't answer. Go back and continue to try again." is drawn
    /// once, under Create Account…, which takes it as its hint; Forgot Password? stays enabled, since it waits for no
    /// probe.
    @Test func gaveUpLineIsDrawnOnceUnderCreateAccount() {
        // Arrange
        let gaveUp = SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .password)]))
            .applying(registration: .temporary(.unavailable), gaveUp: true)
        let sentence = SetupCopy.didNotAnswer("example.org")

        // Act
        let page = SetupPages.page(for: .choosing(gaveUp, nil), context: Self.named)
        let kinds = Self.kinds(page)

        // Assert
        #expect(kinds.filter { $0 == "line:\(sentence)" }.count == 1)
        let index = kinds.firstIndex(of: "line:\(sentence)") ?? 0
        #expect(index > 0 && kinds[index - 1].hasPrefix("create:"))
        let links = page.parts.compactMap { part -> SetupLink? in
            switch part {
            case .trailingLink(let link), .createAccount(let link, _): link
            default: nil
            }
        }
        #expect(links.map(\.hint) == [nil, sentence])
        #expect(links.map(\.isEnabled) == [true, false])
    }

    /// Try Again is drawn under a failure the same request can mend only when the window knows the attempt it repeats.
    @Test func tryAgainIsDrawnOnlyWithAnAttemptToRepeat() {
        // Arrange
        var retrying = Self.named
        retrying.retry = .continueWithOAuth
        let options = Self.everyMethod()

        // Act
        let known = SetupPages.page(for: .choosing(options, .browserFailed(code: 3)), context: retrying).notice
        let unknown = SetupPages.page(for: .choosing(options, .browserFailed(code: 3)), context: Self.named).notice

        // Assert
        #expect(known == .weather(AuthCopy.notice(.browserFailed(code: 3)), [SetupLink(SetupCopy.tryAgain, action: .tryAgain)]))
        #expect(unknown == .weather(AuthCopy.notice(.browserFailed(code: 3)), []))
    }

    /// The reset's pages say what happened: an emailed link shows "Check Your Email" with Resend Email; Continue before
    /// the link was opened says to open it; an ended session, a code sent to an untrusted server, a country not chosen
    /// and an empty code each have their own sentence, never the fallback "doesn't offer password reset".
    @Test func resetPagesSayWhatHappened() throws {
        // Arrange
        let server = SetupServer(name: "example.org")
        let email = PasswordResetSession(
            contact: .email("noor@example.org"), validation: ThreePidValidation(sid: "s", clientSecret: "c", submitURL: nil), hosts: AuthFixtures.hosts,
            interactiveSession: nil)
        let phone = PasswordResetSession(
            contact: .phone(try PhoneNumber(country: "GB", number: "07700900123")),
            validation: ThreePidValidation(sid: "s", clientSecret: "c", submitURL: try EndpointURL("https://example.org/submit")), hosts: AuthFixtures.hosts,
            interactiveSession: nil)
        func page(_ state: PasswordResetState, _ media: ResetMedia = .email) -> SetupPage {
            SetupResetPages.page(state, media: media, server: server, context: Self.named, mismatch: false)
        }

        // Act
        let checkEmail = page(.followingLink(email, nil))
        let early = page(.choosingPassword(email, .followTheLinkFirst)).notice
        let expired = page(.askingContact(.sessionExpired)).notice
        let untrusted = page(.askingContact(.untrustedServer), .phone).notice
        let noCountry = page(.askingContact(.countryUnusable), .phone).notice
        let emptyCode = page(.enteringCode(phone, .codeUnusable(.empty)), .phone).notice

        // Assert
        #expect(checkEmail.title == SetupCopy.checkEmail)
        #expect(Self.kinds(checkEmail) == ["centred:\(SetupCopy.resendEmail)"])
        #expect(early == .weather(SetupCopy.openLinkFirst, []))
        #expect(expired == .weather(SetupCopy.resetExpired, []))
        #expect(untrusted == .weather(SetupCopy.resetUntrustedServer("example.org"), []))
        #expect(noCountry == .weather(AuthCopy.notice(.phoneRegionNeeded), []))
        #expect(emptyCode == .refusal(AuthCopy.validationCodeProblem(.empty)))
    }

    /// A text-message link presents one Continue and no typed code or unavailable resend.
    @Test func linkOnlyPhoneResetExplainsTheLinkAndOffersNoResend() throws {
        // Arrange
        let server = SetupServer(name: "example.org")
        let number = try PhoneNumber(country: "GB", number: "07700900123")
        let session = PasswordResetSession(
            contact: .phone(number), validation: ThreePidValidation(sid: "s", clientSecret: "c", submitURL: nil), hosts: AuthFixtures.hosts,
            interactiveSession: nil)

        // Act
        let page = SetupResetPages.page(.followingLink(session, nil), media: .phone, server: server, context: Self.named, mismatch: false)

        // Assert
        #expect(page.title == SetupCopy.checkMessagesTitle)
        #expect(page.body == .text(SetupCopy.runs(SetupCopy.sentText(server.name, to: number.number), emphasising: number.number)))
        #expect(page.parts.isEmpty && page.footer.trailing?.action == .submitResetCode)
    }
}
