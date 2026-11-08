import AppKit
import FabricAPI
import FabricCore
import Testing

@testable import FabricAccount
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

    /// The window's frames (3.22.1) with Slack's sign-in page in it (`states/002`): content 1280 × 800 pt, transparent
    /// title bar, not resizable, zoom disabled, no footer bar; the 400 pt column centred horizontally and vertically
    /// (within 1 pt) under the title bar, with no scroll view, the title free to run wider than the column; the primary
    /// the column's width and 44 pt tall, 20 pt under the password's Forgot Password? and above the "OR" divider, and
    /// Back centred at the column's foot; a page taller than its space scrolls.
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
        let space = 800 - SetupPageView.titleBarHeight
        let fitted = (column: view.column.frame, scrolls: view.scrollView != nil, height: view.columnHeight)
        let primary = try #require(view.trailingButton).frame
        let leading = try #require(view.leadingButton).frame
        let forgot = try #require(view.column.subviews.first { ($0 as? NSButton)?.title == SetupCopy.forgotPassword }).frame
        let divider = try #require(view.column.subviews.first { ($0 as? SetupLabel)?.stringValue == SetupCopy.or.uppercased() }).frame
        let title = try #require(view.column.subviews.first { ($0 as? SetupLabel)?.stringValue == page.title })
        let tallController = SetupWindowController(page: tall, appIcon: nil)
        tallController.pageView.layoutSubtreeIfNeeded()

        // Assert
        #expect(view.frame.size == NSSize(width: 1280, height: 800))
        #expect(!window.styleMask.contains(.resizable) && window.styleMask.contains(.fullSizeContentView))
        #expect(window.titlebarAppearsTransparent && window.titleVisibility == .hidden)
        #expect(window.standardWindowButton(.zoomButton)?.isEnabled != true)
        #expect(view.rowWidth == 400)
        #expect(primary == CGRect(x: 440, y: forgot.maxY + 20, width: 400, height: 44))
        #expect(primary.maxY < divider.minY)
        #expect(abs(leading.midX - 640) <= 0.5)
        #expect(!fitted.scrolls)
        #expect(abs((fitted.column.minY - SetupPageView.titleBarHeight) - (space - fitted.height) / 2) <= 1)
        #expect(view.column.subviews.filter { $0 !== title }.map { ($0 as? SetupFieldBox)?.boxFrame ?? $0.frame }.allSatisfy { $0.minX >= 440 && $0.maxX <= 840 })
        #expect(title.frame.minX >= 340 && title.frame.maxX <= 940)
        #expect(tallController.pageView.scrollView != nil)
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
                let view = SetupPageView(page: page, appIcon: nil)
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
            let controller = SetupWindowController(page: page, appIcon: nil)
            controller.pageView.layoutSubtreeIfNeeded()
            let report = AccessibilityAudit.audit(controller.pageView)
            unlabelled += report.findings.compactMap { finding in
                if case .missingLabel(let path, let role) = finding { "\(role) at \(path.joined(separator: " > "))" } else { nil }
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

    /// When both probes gave up, "example.org didn't answer. Go back and continue to try again." is drawn once, under
    /// Create Account…, and both disabled links take it as their hint.
    @Test func gaveUpLineIsDrawnOnceUnderCreateAccount() {
        // Arrange
        let gaveUp = SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .password)]))
            .applying(.temporary(.unavailable), gaveUp: true).applying(registration: .temporary(.unavailable), gaveUp: true)
        let sentence = SetupCopy.didNotAnswer("example.org")

        // Act
        let page = SetupPages.page(for: .choosing(gaveUp, nil), context: Self.named)
        let kinds = Self.kinds(page)

        // Assert
        #expect(kinds.filter { $0 == "line:\(sentence)" }.count == 1)
        let index = kinds.firstIndex(of: "line:\(sentence)") ?? 0
        #expect(index > 0 && kinds[index - 1].hasPrefix("create:"))
        let hints = page.parts.compactMap { part -> String? in
            switch part {
            case .trailingLink(let link), .createAccount(let link, _): link.hint
            default: nil
            }
        }
        #expect(hints == [sentence, sentence])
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
        let checkEmail = page(.followingLink(email))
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
}
