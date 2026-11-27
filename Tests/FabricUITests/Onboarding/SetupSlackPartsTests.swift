import AppKit
import FabricComponents
import FabricAPI
import FabricCore
import FabricPresentation
import Testing

@testable import FabricAccount
@testable import FabricUI

/// The setup window's parts measured against Slack's (DESIGN 3.22.2, 3.23): Try Again as a link, the onboarding step's
/// skip, buttons and fields, the checkbox's edge, the error line's triangle, a long server name in the user name field,
/// and the checkbox and region pop-up leaving the focus where a click finds it.
@MainActor
@Suite(.serialized)
struct SetupSlackPartsTests {
    /// The recovery key the first-run pages show.
    static let recoveryKey = "EsTj 3yST y93F SLpB jJsz eAXc 2XzA ygD3 w69H fGaN TKBj jXEd"

    /// Try Again under a failed sign-in is a 13 pt Lato link in `link`, drawn as Forgot Password?'s own Try Again is and
    /// as Slack's inline "Try again?" (`states/026`): no bezel, no system font.
    @Test func tryAgainIsALinkAsEveryOtherLinkOfThePage() throws {
        // Arrange
        var retrying = SetupPagesTests.named
        retrying.retry = .signInWithPassword
        let methods = SetupPages.page(for: .choosing(SetupPagesTests.everyMethod(), .connection(.offline)), context: retrying)
        let reset = SetupResetPages.page(
            .askingContact(.connection(.offline)), media: .email, server: SetupServer(name: "example.org"), context: SetupPagesTests.named, mismatch: false)

        // Act
        var looks: [(bordered: Bool, font: NSFont?, ink: Int)] = []
        for page in [methods, reset] {
            let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
            let window = SetupFlowHarness.window(showing: view)
            window.appearance = NSAppearance(named: .aqua)
            view.layoutSubtreeIfNeeded()
            let buttons = SetupPagesTests.descendants(of: view.column).compactMap { $0 as? NSButton }
            let button = try #require(buttons.first { $0.title == SetupCopy.tryAgain })
            let run = SetupPagesTests.firstRun(of: button.attributedTitle)
            var ink: CGColor?
            NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance { ink = run?[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self]?.cgColor }
            looks.append((button.isBordered, run?[AttributeScopes.AppKitAttributes.FontAttribute.self], SetupPagesTests.hex(ink)))
            window.close()
        }

        // Assert
        #expect(looks.count == 2)
        for look in looks {
            #expect(!look.bordered, "Try Again draws a bezel")
            #expect(look.font?.familyName == "Lato" && look.font?.pointSize == 13, "\(String(describing: look.font))")
            #expect(SetupPagesTests.near(look.ink, 0x1264A3), "\(String(look.ink, radix: 16))")
        }
    }

    /// The skip of an onboarding step is Slack's "Skip this step" (gallery `02-desktop-onboarding/05`): 18 pt Lato Bold in
    /// `metaText`; a sign-in page's Back keeps its 15 pt.
    @Test func onboardingSkipIsSlacksSkipThisStep() throws {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: false)
        let steps: [FirstRunStep] = [.verify, .keepSafe, .notify, .loginItems]
        let methods = SetupPages.page(for: .choosing(SetupPagesTests.everyMethod(), nil), context: SetupPagesTests.named)

        // Act
        var skips: [String: NSFont] = [:]
        for step in steps {
            let view = SetupPageView(page: plan.page(step, recoveryKey: Self.recoveryKey), appIcon: nil, options: .fixed(.standard))
            let button = try #require(view.leadingButton)
            skips[button.title] = SetupPagesTests.firstRun(of: button.attributedTitle)?[AttributeScopes.AppKitAttributes.FontAttribute.self]
        }
        let back = try #require(SetupPageView(page: methods, appIcon: nil, options: .fixed(.standard)).leadingButton)
        let backFont = SetupPagesTests.firstRun(of: back.attributedTitle)?[AttributeScopes.AppKitAttributes.FontAttribute.self]

        // Assert
        #expect(Set(skips.keys) == [SetupCopy.skipForNow, SetupCopy.later, SetupCopy.notNow])
        for (title, font) in skips {
            #expect(font.familyName == "Lato" && font.pointSize == 18, "\(title): \(font)")
            #expect(NSFontManager.shared.traits(of: font).contains(.boldFontMask), "\(title): \(font)")
        }
        #expect(backFont?.pointSize == 15, "\(String(describing: backFont))")
    }

    /// The recovery card uses compact 36 pt file actions, 14 pt bold text and a one-point edge.
    /// The first-run field retains its 8 pt corner, while the sign-in field uses 12 pt.
    @Test func keepSafeStepUsesSlacksStepButtonsAndField() throws {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false)
        let view = SetupPageView(page: plan.page(.keepSafe, recoveryKey: Self.recoveryKey), appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        let signIn = SetupPageView(page: SetupPages.page(for: .askingServer(nil), context: SetupContext()), appIcon: nil, options: .fixed(.standard))
        let signInWindow = SetupFlowHarness.window(showing: signIn)

        // Act
        view.layoutSubtreeIfNeeded()
        signIn.layoutSubtreeIfNeeded()
        let buttons = view.column.subviews.compactMap { $0 as? SetupMethodButton }.sorted { $0.frame.minX < $1.frame.minX }
        let fonts = buttons.map { SetupPagesTests.firstRun(of: $0.attributedTitle)?[AttributeScopes.AppKitAttributes.FontAttribute.self] }
        let stepRadius = view.box(of: .lastGroup)?.plateRadius
        let signInRadius = signIn.box(of: .server)?.plateRadius

        // Assert
        #expect(buttons.map(\.method.title) == [SetupCopy.copyKey, SetupCopy.saveKey], "\(buttons.map(\.method.title))")
        #expect(buttons.allSatisfy { $0.frame.height == 36 && $0.cornerRadius == 8 && $0.edgeLine == 1 }, "\(buttons.map(\.frame))")
        #expect(fonts.allSatisfy { $0?.pointSize == 14 && $0.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true }, "\(fonts)")
        #expect(buttons.first?.frame.minX == SetupPageView.stepLeadingInset, "\(buttons.map(\.frame))")
        #expect(buttons.count == 2 && buttons[1].frame.minX - buttons[0].frame.maxX == 20 && buttons[0].frame.minY == buttons[1].frame.minY)
        #expect(stepRadius == 8, "\(String(describing: stepRadius))")
        #expect(signInRadius == 12, "\(String(describing: signInRadius))")
        window.close()
        signInWindow.close()
    }

    /// Keep Your Messages Safe says what its field is for in a line between the recovery key's buttons and the field,
    /// which stays while the field holds what was typed (V1N-10: typed into, the field was a blank box nothing named).
    @Test func keepSafeSaysWhatItsFieldIsForWhileItHoldsText() throws {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: false, hasRecovery: false)
        let view = SetupPageView(page: plan.page(.keepSafe, recoveryKey: Self.recoveryKey, values: [.lastGroup: "zzzz"]), appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)

        // Act
        view.apply([.lastGroup: "zzzz"])
        view.layoutSubtreeIfNeeded()
        let line = view.column.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == SetupCopy.lastGroupLine && !$0.isHidden }
        let field = view.box(of: .lastGroup)
        let buttons = view.column.subviews.compactMap { $0 as? SetupMethodButton }
        let lineFrame = line.map { view.column.convert($0.frame, to: nil) }
        let fieldFrame = field.map { $0.convert($0.bounds, to: nil) }
        let buttonFrame = buttons.first.map { view.column.convert($0.frame, to: nil) }
        window.close()

        // Assert
        #expect(lineFrame != nil, "the page draws the line saying what to type")
        #expect((lineFrame?.minY ?? 0) >= (fieldFrame?.maxY ?? .infinity), "the line \(String(describing: lineFrame)) is over the field \(String(describing: fieldFrame))")
        #expect((lineFrame?.maxY ?? .infinity) <= (buttonFrame?.minY ?? 0), "the line \(String(describing: lineFrame)) is under Copy \(String(describing: buttonFrame))")
    }

    /// Keep Your Messages Safe opened again with Last Group of the Key already typed gives the focus to that field:
    /// Copy and Save to File… are drawn as step buttons but belong to the recovery key, not to the page's methods, so the
    /// page's first-method rule passes them by. A page whose only controls are methods (Verify This Mac) still starts on
    /// its first method button.
    @Test func keepSafeWithTheLastGroupTypedFocusesTheField() throws {
        // Arrange
        let plan = FirstRunPlan(user: "@noor:example.org", hasIdentityWithOtherDevices: true, hasRecovery: false)
        let typed = String(Self.recoveryKey.split(separator: " ").last ?? "")
        let keepSafe = SetupPageView(page: plan.page(.keepSafe, recoveryKey: Self.recoveryKey, values: [.lastGroup: typed]), appIcon: nil, options: .fixed(.standard))
        let verify = SetupPageView(page: plan.page(.verify), appIcon: nil, options: .fixed(.standard))
        let keepSafeWindow = SetupFlowHarness.window(showing: keepSafe)
        let verifyWindow = SetupFlowHarness.window(showing: verify)

        // Act
        keepSafe.apply([.lastGroup: typed])
        keepSafe.layoutSubtreeIfNeeded()
        let focus = keepSafe.initialFocus
        let stepButtons = keepSafe.column.subviews.compactMap { $0 as? SetupMethodButton }.map(\.method.title)
        let verifyFocus = verify.initialFocus as? SetupMethodButton
        keepSafeWindow.close()
        verifyWindow.close()

        // Assert
        #expect(stepButtons == [SetupCopy.copyKey, SetupCopy.saveKey], "\(stepButtons)")
        #expect(focus != nil && focus === keepSafe.field(.lastGroup), "the focus goes to \(String(describing: focus))")
        #expect(verifyFocus?.method.title == SetupCopy.useAnotherDevice, "\(String(describing: verifyFocus?.method.title))")
    }

    /// The unticked checkbox's edge is Slack's #767676 (`states/030` at 2x), read from the drawn square.
    @Test func untickedCheckboxEdgeIsSlacks() throws {
        // Arrange
        let box = SetupCheckboxButton(title: SetupCopy.signOutOthers, isOn: false, contrast: .standard)
        let window = SetupFlowHarness.window(showing: NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 40)))
        window.appearance = NSAppearance(named: .aqua)
        box.frame = NSRect(origin: .zero, size: box.intrinsicContentSize)
        window.contentView?.addSubview(box)

        // Act
        let cached = try #require(box.bitmapImageRepForCachingDisplay(in: box.bounds))
        box.cacheDisplay(in: box.bounds, to: cached)
        let bitmap = try #require(cached.converting(to: .sRGB, renderingIntent: .default))
        let scale = CGFloat(bitmap.pixelsWide) / box.bounds.width
        let square = box.squareRect
        let edge = try #require(bitmap.colorAt(x: Int((square.minX + 0.25) * scale), y: Int(square.midY * scale)))
        let ink = [edge.redComponent, edge.greenComponent, edge.blueComponent].reduce(0) { ($0 << 8) | Int(($1 * 255).rounded()) }
        window.close()

        // Assert
        #expect(SetupPagesTests.near(ink, 0x767676), "\(String(ink, radix: 16))")
    }

    /// The triangle before a refusal is Slack's (`states/030` at 2x: 24 × 20 px): its ink 12 pt wide and 10 pt tall,
    /// read from the glyph's view as the window draws it at 2x (the view as large as its image, so nothing of the image
    /// is cut off the reading), and standing on the sentence's first baseline.
    @Test func refusalTriangleIsSlacksSize() throws {
        // Arrange
        let options = SignInOptions(AuthFixtures.legacyProfile([LoginFlow(type: .password)]))
        let typed = SetupContext(serverName: "example.org", values: [.server: "example.org", .account: "noor", .password: "secret"])
        let view = SetupPageView(page: SetupPages.page(for: .choosing(options, .wrongCredentials), context: typed), appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        view.layoutSubtreeIfNeeded()
        let (sentence, glyph) = try SetupPagesTests.warning(in: view.column, sentence: SetupCopy.wrongAccountOrPassword)

        // Act
        let bitmap = try #require(glyph.bitmapImageRepForCachingDisplay(in: glyph.bounds))
        glyph.cacheDisplay(in: glyph.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / glyph.bounds.width
        let inked = (0..<bitmap.pixelsWide).flatMap { x in
            (0..<bitmap.pixelsHigh).compactMap { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.12 ? (x, y) : nil }
        }
        let columns = inked.map(\.0)
        let rows = inked.map(\.1)
        let width = CGFloat((columns.max() ?? 0) - (columns.min() ?? 0) + 1) / scale
        let height = CGFloat((rows.max() ?? 0) - (rows.min() ?? 0) + 1) / scale
        let baseline = sentence.frame.minY + 18 + SetupText.fieldLineFont.descender
        let inkBottom = glyph.frame.minY + CGFloat((rows.max() ?? 0) + 1) / scale
        window.close()

        // Assert
        #expect(sentence.stringValue == SetupCopy.wrongAccountOrPassword)
        #expect(scale == 2, "drawn at \(scale)x")
        #expect(glyph.image?.size == glyph.frame.size, "a \(String(describing: glyph.image?.size)) image in a \(glyph.frame.size) frame")
        #expect(abs(width - 12) <= 0.25, "the triangle's ink is \(width) pt wide")
        #expect(abs(height - 10) <= 0.25, "the triangle's ink is \(height) pt tall")
        #expect(abs(inkBottom - baseline) <= 0.5, "the triangle's ink ends at \(inkBottom), the baseline is at \(baseline)")
    }

    /// A long server name keeps Create Account's user name usable: the suffix takes at most half the box's text room,
    /// cut in its middle, and stays inside the box, so the field keeps the other half for what the user types.
    @Test func longServerNameStaysInsideTheUserNameBox() throws {
        // Arrange
        let server = "matrix.a-very-long-organisation-name.example.org"
        let page = SetupPages.createAccountPage(
            server: SetupServer(name: server), problem: nil, busy: false, context: SetupContext(serverName: server, values: [.server: server]))
        let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        let box = try #require(view.box(of: .userName))

        // Act
        view.apply([.userName: "noor"])
        view.layoutSubtreeIfNeeded()
        box.layoutSubtreeIfNeeded()
        let suffix = try #require(box.suffixLabel)
        let room = box.boxRect.width - 2 * SetupFieldBox.textInset
        let fieldWidth = box.field.frame.width
        window.close()

        // Assert
        #expect(suffix.stringValue == ":\(server)")
        #expect(suffix.frame.maxX <= box.boxRect.maxX - SetupFieldBox.textInset + suffix.textInset + 0.5, "the suffix ends at \(suffix.frame.maxX) in \(box.boxRect)")
        #expect(fieldWidth >= room / 2 - 0.5, "the field keeps \(fieldWidth) of \(room)")
        #expect(suffix.frame.width < suffix.fittingWidth, "the suffix was not cut: \(suffix.frame.width) of \(suffix.fittingWidth)")
    }

    /// A click on "Sign out of your other devices" or on the region pop-up leaves the field being edited as it is, as
    /// the system's checkbox and pop-up do with Keyboard Navigation off: a click makes the clicked view first responder
    /// only when it accepts the focus (`acceptsFirstResponder`), and with Keyboard Navigation off neither does. With
    /// Keyboard Navigation on, each accepts it, and Tab still reaches each.
    @Test func checkboxAndRegionPopUpTakeTheFocusOnlyWithKeyboardNavigation() throws {
        // Arrange
        let session = PasswordResetSession(
            contact: .email("noor@example.org"), validation: ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: nil), hosts: AuthFixtures.hosts,
            interactiveSession: nil)
        let reset = SetupPageView(
            page: SetupResetPages.page(.choosingPassword(session, nil), media: .email, server: SetupServer(name: "example.org"), context: SetupPagesTests.named, mismatch: false),
            appIcon: nil, options: .fixed(.standard))
        var number = SetupPagesTests.named
        number.values[.account] = "07700 900123"
        number.region = PhoneRegion(code: "GB")
        let methods = SetupPageView(page: SetupPages.page(for: .choosing(SetupPagesTests.everyMethod(), nil), context: number), appIcon: nil, options: .fixed(.standard))
        let resetWindow = SetupFlowHarness.window(showing: reset)
        let methodsWindow = SetupFlowHarness.window(showing: methods)
        let checkbox = try #require(reset.column.subviews.compactMap { $0 as? SetupCheckboxButton }.first)
        let popUp = try #require(methods.column.subviews.compactMap { $0 as? SetupSelectBox }.first?.popUp)
        let password = try #require(reset.field(.verifyPassword))
        resetWindow.makeFirstResponder(password)

        // Act
        reset.keyboardNavigation = { false }
        methods.keyboardNavigation = { false }
        let clicked = (checkbox: checkbox.acceptsFirstResponder, popUp: popUp.acceptsFirstResponder)
        reset.keyboardNavigation = { true }
        methods.keyboardNavigation = { true }
        let navigated = (checkbox: checkbox.acceptsFirstResponder, popUp: popUp.acceptsFirstResponder)
        let tabbed = reset.moveFocus(from: password, forward: true) && resetWindow.firstResponder === checkbox

        // Assert
        #expect(!clicked.checkbox && !clicked.popUp, "a click takes the focus: \(clicked)")
        #expect(navigated.checkbox && navigated.popUp, "\(navigated)")
        #expect(tabbed, "Tab from Verify Password went to \(String(describing: resetWindow.firstResponder))")
        resetWindow.close()
        methodsWindow.close()
    }
}
