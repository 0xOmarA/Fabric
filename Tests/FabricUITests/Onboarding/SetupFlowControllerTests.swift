import AppKit
import FabricAPI
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestTime
import Testing

@testable import FabricAccount
@testable import FabricUI

/// The setup window's controllers over the production models (DESIGN 3.22): every control does what its page says, in a
/// window, with typing that keeps its field, Try Again repeating the attempt that failed, Use Anyway and Change, the
/// region pop-up, the password sign-in, Create Account… and Forgot Password?'s pages.
@MainActor
@Suite(.serialized)
struct SetupFlowControllerTests {
    /// An accountless first page has no dismissal and leaves the empty sign-in available on Escape.
    @Test func accountlessEntryHasNoEscapeAction() {
        // Arrange
        let flow = SetupFlowHarness(ScriptedSignInBackend.Script())

        // Act
        flow.controller.cancelOperation(nil)

        // Assert
        #expect(flow.controller.model.state == .askingServer(nil))
        #expect(flow.controller.pageView.page.footer.leading == nil)
        #expect(flow.backend.calls.isEmpty)
    }

    /// The account every sign-in creates.
    nonisolated static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// A server offering the password method and Forgot Password? by email.
    nonisolated static let passwordServer = AuthFixtures.legacyProfile([LoginFlow(type: .password)])
    /// A password that meets the strength rule.
    static let strongPassword = "Lantern-41!"

    /// Step 1 to the method page of `server`'s look-up, the server field holding `server` as typed.
    static func signedInTo(_ server: String, flow: SetupFlowHarness) async {
        flow.controller.pageView.apply([.server: server])
        flow.controller.edit(.server, text: server)
        flow.controller.perform(.submitServer)
        await flow.settle()
    }

    /// Typing into step 1 changes the page on the first character, and every later character still reaches the same field, which stays in the window being edited; the method page's account field keeps its
    /// editing too when the text starts reading as a number and the region pop-up appears under it.
    @Test func typingKeepsTheFieldBeingEdited() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        let flow = SetupFlowHarness(script)
        let server = try #require(flow.controller.pageView.field(.server))
        let continuesBefore = flow.controller.pageView.page.footer.trailing?.isEnabled

        // Act
        try flow.type("example.org", into: .server)
        let serverEditor = server.currentEditor()
        let serverFocused = flow.window.firstResponder === serverEditor
        flow.controller.perform(.submitServer)
        await flow.settle()
        try flow.type("0770", into: .account)
        let account = try #require(flow.controller.pageView.field(.account))

        // Assert
        #expect(continuesBefore == true)
        #expect(server.stringValue == "example.org")
        #expect(serverEditor != nil)
        #expect(serverFocused)
        #expect(account.stringValue == "0770")
        #expect(account.currentEditor() != nil)
        #expect(flow.controller.pageView.page.parts.contains(.regionPopUp(PhoneRegion(code: "GB"))))
        #expect(flow.controller.context.values[.account] == "0770")
    }

    /// With no region on the Mac the pop-up offers every country under "Choose a Country or Region", and a number is not
    /// sent; choosing France sends the number as dialled from France.
    @Test func regionPopUpChoosesWhereANumberIsDialledFrom() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        let flow = SetupFlowHarness(script, region: nil)
        await Self.signedInTo("example.org", flow: flow)
        try flow.type("07700 900123", into: .account)
        flow.controller.edit(.password, text: "secret")
        let popUp = try #require(flow.regionPopUp)
        let unchosen = popUp.titleOfSelectedItem
        flow.controller.perform(.signInWithPassword)
        let refused = flow.model.state
        let france = try #require(popUp.itemArray.first { $0.representedObject as? String == "FR" })

        // Act
        popUp.select(france)
        popUp.sendAction(popUp.action, to: popUp.target)
        flow.controller.perform(.signInWithPassword)
        await flow.settle()

        // Assert
        #expect(unchosen == SetupCopy.chooseRegion)
        #expect(popUp.numberOfItems > 200)
        guard case .choosing(_, .phoneRegionNeeded) = refused else {
            Issue.record("a number without a region was not refused: \(refused)")
            return
        }
        #expect(flow.model.phoneRegion == PhoneRegion(code: "FR"))
        #expect(flow.controller.context.region == PhoneRegion(code: "FR"))
        #expect(popUp.titleOfSelectedItem == france.title)
        #expect(flow.backend.calls.last == .password(.phone(country: "FR", phone: "07700 900123", extensions: JSONObject())))
    }

    /// Try Again repeats the attempt that failed: the password sign-in whose request found the server down, and the
    /// device grant whose code expired.
    @Test func tryAgainRepeatsTheAttemptThatFailed() async throws {
        // Arrange
        let profile = try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: true, legacy: [LoginFlow(type: .password)])
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(profile) }
        script.password = { () async throws(SignInFailure) -> SignedInSession in throw .network(.serverUnavailable(status: 503)) }
        script.deviceGrant = { _ async throws(OAuthFailure) -> SignedInSession in throw .deviceGrantExpired }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        flow.controller.edit(.account, text: "noor")
        flow.controller.edit(.password, text: "secret")
        flow.controller.perform(.signInWithPassword)
        await flow.settle()
        let passwordNotice = flow.controller.pageView.page.notice

        // Act
        flow.controller.perform(.tryAgain)
        await flow.settle()
        flow.controller.perform(.signInWithAnotherDevice)
        await flow.settle()
        let grantNotice = flow.controller.pageView.page.notice
        flow.controller.perform(.tryAgain)
        await flow.settle()

        // Assert
        let tryAgain = [SetupLink(SetupCopy.tryAgain, action: .tryAgain)]
        #expect(passwordNotice == .weather(AuthCopy.notice(.connection(.serverUnavailable)), tryAgain))
        #expect(grantNotice == .weather(AuthCopy.notice(.codeExpired), tryAgain))
        #expect(flow.backend.calls.filter { $0 == .password(.user("noor")) }.count == 2)
        #expect(flow.backend.calls.filter { $0 == .deviceGrant }.count == 2)
    }

    /// A request disables the page's fields, which ends their editing (3.22.2's busy state); when it fails, the focus
    /// comes back without a click: to step 1's field after "Couldn't find a Matrix server…" and after the callout, with
    /// the caret where it was, and to the password after "The account or password is incorrect.", its text selected so
    /// what is typed next replaces it (3.22.13).
    @Test func focusComesBackWhenARequestFails() async throws {
        // Arrange
        let typo = try ServerName("exmaple.org")
        let unshared = try ServerName("example.net")
        var script = ScriptedSignInBackend.Script()
        script.discovery = { input in
            switch input {
            case .serverName(typo): .failed(.versionsUnreachable(.serverUnavailable(status: 502)))
            case .serverName(unshared): .prompt(.wellKnownUnavailable(.serverUnavailable(status: 503)))
            default: .ready(Self.passwordServer)
            }
        }
        script.password = { () async throws(SignInFailure) -> SignedInSession in throw .wrongCredentials }
        let missing = SetupFlowHarness(script)
        let callout = SetupFlowHarness(script)
        let wrong = SetupFlowHarness(script)
        try missing.type("exmaple.org", into: .server)
        try callout.type("example.net", into: .server)
        await Self.signedInTo("example.org", flow: wrong)
        try wrong.type("noor", into: .account)
        try wrong.type("secret", into: .password)

        // Act
        missing.controller.perform(.submitServer)
        callout.controller.perform(.submitServer)
        wrong.controller.perform(.signInWithPassword)
        let busyEditors = [missing, callout, wrong].map { flow in
            flow.draw()
            return flow.controller.pageView.page.fields.lazy.compactMap { flow.controller.pageView.field($0.id)?.currentEditor() }.first
        }
        let busy = [missing, callout, wrong].map(\.controller.pageView.page.isBusy)
        for flow in [missing, callout, wrong] {
            await flow.settle()
        }
        let password = try #require(wrong.controller.pageView.field(.password))
        let selected = password.currentEditor()?.selectedRange
        try SetupFlowHarness.type("t", into: password, laying: wrong.controller.view)

        // Assert
        #expect(busy == [true, true, true])
        #expect(busyEditors.allSatisfy { $0 == nil }, "a busy page left a field being edited")
        #expect(missing.controller.pageView.page.notice == .weather(SetupCopy.noServer("exmaple.org"), []))
        #expect(callout.controller.pageView.page.notice == SetupPages.callout(.wellKnownUnavailable(.serverUnavailable(status: 503)), context: callout.controller.context))
        for flow in [missing, callout] {
            let server = try #require(flow.controller.pageView.field(.server))
            #expect(server.currentEditor() != nil && flow.window.firstResponder === server.currentEditor())
            #expect(server.currentEditor()?.selectedRange == NSRange(location: 11, length: 0))
        }
        #expect(wrong.controller.pageView.page.notice == .refusal(SetupCopy.wrongAccountOrPassword))
        #expect(selected == NSRange(location: 0, length: 6))
        #expect(password.stringValue == "t")
    }

    /// Tab moves from the account field to the password field and Shift-Tab back (3.22.5), in a window that, as the main
    /// window, never recalculates its key-view loop and whose method page made both fields after the window existed, so
    /// neither is in the window's loop.
    @Test func tabMovesBetweenTheFieldsTheWindowNeverLooped() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        try flow.type("noor", into: .account)
        let account = try #require(flow.controller.pageView.field(.account))
        let password = try #require(flow.controller.pageView.field(.password))

        // Act
        let looping = flow.window.autorecalculatesKeyViewLoop
        try #require(account.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertTab(_:)))
        let afterTab = flow.window.firstResponder
        let passwordEditor = password.currentEditor()
        try #require(passwordEditor as? NSTextView).doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        let afterBacktab = flow.window.firstResponder

        // Assert
        #expect(!looping)
        #expect(passwordEditor != nil && afterTab === passwordEditor, "Tab left the focus on \(String(describing: afterTab))")
        #expect(account.currentEditor() != nil && afterBacktab === account.currentEditor(), "Shift-Tab left the focus on \(String(describing: afterBacktab))")
        #expect(account.stringValue == "noor")
    }

    /// Step 1's Continue stays pressable over the empty field, as Slack's sign-in button does (`states/001`, `states/002`):
    /// pressing it looks nothing up and says what to enter, with the field still being edited.
    @Test func continueOverTheEmptyServerFieldSaysWhatToEnter() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        let flow = SetupFlowHarness(script)
        let server = try #require(flow.controller.pageView.field(.server))
        flow.window.makeFirstResponder(server)
        let pressable = flow.controller.pageView.trailingButton?.isEnabled

        // Act
        flow.controller.pageView.trailingButton?.performClick(nil)
        await flow.settle()

        // Assert
        #expect(pressable == true)
        #expect(flow.controller.pageView.page.notice == .weather(AuthCopy.serverProblem(.entry(.empty)), []))
        #expect(flow.backend.calls.isEmpty, "\(flow.backend.calls)")
        #expect(server.currentEditor() != nil && flow.window.firstResponder === server.currentEditor())
    }

    /// The method page's Continue stays pressable over empty fields, as Slack's sign-in button does (`states/001`): over an
    /// empty password it sends nothing and refuses the field with "Enter your password.", which goes when the user types
    /// into it; the account field, when the page has one, is asked for first.
    @Test func continueOverAnEmptyPasswordAsksForIt() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        let pressable = flow.controller.pageView.trailingButton?.isEnabled
        let callsBefore = flow.backend.calls

        // Act
        flow.controller.perform(.signInWithPassword)
        let noAccount = flow.controller.pageView.page
        try flow.type("noor", into: .account)
        flow.controller.perform(.signInWithPassword)
        let noPassword = flow.controller.pageView.page
        try flow.type("s", into: .password)
        let typing = flow.controller.pageView.page

        // Assert
        #expect(pressable == true)
        #expect(noAccount.notice == .refusal(SetupCopy.enterAccount) && noAccount.refusedField == .account, "\(String(describing: noAccount.notice))")
        #expect(noPassword.notice == .refusal(SetupCopy.enterPassword) && noPassword.refusedField == .password, "\(String(describing: noPassword.notice))")
        #expect(typing.notice == nil, "\(String(describing: typing.notice))")
        #expect(flow.backend.calls == callsBefore, "\(flow.backend.calls)")
    }

    /// Use a Sign-In Code…'s Continue stays pressable over the empty field (Slack's sign-in button, `states/003`): pressed
    /// there it sends nothing and refuses the field with "Enter the sign-in code.", which goes when the user types.
    @Test func signInCodeContinueOverAnEmptyFieldAsksForIt() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(AuthFixtures.legacyProfile([LoginFlow(type: .password), LoginFlow(type: .token, getLoginToken: true)])) }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        flow.controller.perform(.openSignInCode)
        let pressable = flow.controller.pageView.trailingButton?.isEnabled
        let callsBefore = flow.backend.calls

        // Act
        flow.controller.perform(.submitSignInCode)
        let refused = flow.controller.pageView.page
        try flow.type("4", into: .signInCode)
        let typing = flow.controller.pageView.page

        // Assert
        #expect(pressable == true)
        #expect(refused.notice == .refusal(SetupCopy.enterSignInCode) && refused.refusedField == .signInCode, "\(String(describing: refused.notice))")
        #expect(typing.notice == nil, "\(String(describing: typing.notice))")
        #expect(flow.backend.calls == callsBefore, "\(flow.backend.calls)")
    }

    /// Forgot Password?'s Continue stays pressable over empty fields on every step: over the empty address it sends
    /// nothing and refuses the address field; over an empty new password it changes nothing and refuses the new
    /// password's field, under that field rather than at the page's foot.
    @Test func resetContinueOverEmptyFieldsAsksForThem() async throws {
        // Arrange
        let link = ThreePidValidation(sid: "sid-1", clientSecret: "secret", submitURL: nil)
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        script.resetRequest = { contact, hosts in .sent(PasswordResetSession(contact: contact, validation: link, hosts: hosts, interactiveSession: nil)) }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        flow.controller.perform(.forgotPassword)
        let contactPressable = flow.controller.pageView.trailingButton?.isEnabled

        // Act
        flow.controller.perform(.requestReset)
        let noAddress = flow.controller.pageView.page
        let requestsAfterEmpty = flow.backend.calls.filter { if case .resetRequest = $0 { true } else { false } }.count
        flow.controller.edit(.resetContact, text: "noor@example.org")
        let typed = flow.controller.pageView.page
        flow.controller.perform(.requestReset)
        await flow.settle()
        flow.controller.perform(.submitResetCode)
        await flow.settle()
        let passwordPressable = flow.controller.pageView.trailingButton?.isEnabled
        flow.controller.perform(.resetPassword)
        await flow.settle()
        let noPassword = flow.controller.pageView.page

        // Assert
        #expect(contactPressable == true)
        #expect(noAddress.notice == .refusal(SetupCopy.enterEmail) && noAddress.refusedField == .resetContact, "\(String(describing: noAddress.notice))")
        #expect(requestsAfterEmpty == 0)
        #expect(typed.notice == nil, "\(String(describing: typed.notice))")
        #expect(passwordPressable == true)
        #expect(noPassword.notice == .refusal(SetupCopy.enterNewPassword) && noPassword.refusedField == .newPassword, "\(Self.kinds(noPassword))")
        #expect(!flow.backend.calls.contains { if case .reset = $0 { true } else { false } }, "\(flow.backend.calls)")
    }

    /// The texted code's Continue stays pressable over the empty field: pressed there it sends no code and refuses the
    /// field with "Enter the code.".
    @Test func resetCodeContinueOverAnEmptyFieldAsksForIt() async throws {
        // Arrange
        let texted = ThreePidValidation(sid: "sid-2", clientSecret: "secret", submitURL: try EndpointURL("https://example.org/submit"))
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        script.resetRequest = { contact, hosts in .sent(PasswordResetSession(contact: contact, validation: texted, hosts: hosts, interactiveSession: nil)) }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        flow.controller.perform(.forgotPassword)
        flow.controller.edit(.resetContact, text: "07700 900123")
        flow.controller.perform(.requestReset)
        await flow.settle()
        let pressable = flow.controller.pageView.trailingButton?.isEnabled

        // Act
        flow.controller.perform(.submitResetCode)
        await flow.settle()
        let refused = flow.controller.pageView.page

        // Assert
        #expect(refused.title == SetupCopy.enterTheCode)
        #expect(pressable == true)
        #expect(refused.notice == .refusal(AuthCopy.validationCodeProblem(.empty)) && refused.refusedField == .code, "\(String(describing: refused.notice))")
        #expect(!flow.backend.calls.contains { if case .resetCode = $0 { true } else { false } }, "\(flow.backend.calls)")
    }

    /// The part kinds of `page`, for a failure message.
    static func kinds(_ page: SetupPage) -> [String] {
        SetupPagesTests.kinds(page)
    }

    /// Tab from a button of the page (3.22.5) moves to the page's next control in reading order and Shift-Tab back, in a
    /// window that never recalculates its key-view loop; with Keyboard Navigation off, Tab stops only at the fields, so
    /// from the password it goes round to the account, past Forgot Password?, Continue and the links under it.
    @Test func tabFromAPageButtonMovesOnAndKeyboardNavigationDecidesTheButtons() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        try flow.type("noor", into: .account)
        try flow.type("secret", into: .password)
        let view = flow.controller.pageView
        let account = try #require(view.field(.account))
        let password = try #require(view.field(.password))
        let order = view.keyViewOrder
        let after = try #require(order.firstIndex { $0 === password }).advanced(by: 1)
        try #require(order.count > after + 1 && order[after...].allSatisfy { $0 is NSButton }, "\(order)")
        let first = order[after]
        let next = order[after + 1]

        // Act
        view.keyboardNavigation = { false }
        try #require(password.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertTab(_:)))
        let fieldsOnly = flow.window.firstResponder
        let fieldsOnlyIsAccount = account.currentEditor() != nil && fieldsOnly === account.currentEditor()
        view.keyboardNavigation = { true }
        flow.window.makeFirstResponder(password)
        try #require(password.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertTab(_:)))
        let toButton = flow.window.firstResponder
        flow.window.sendEvent(try Self.tab(in: flow.window, shift: false))
        let fromButton = flow.window.firstResponder
        flow.window.sendEvent(try Self.tab(in: flow.window, shift: true))
        let backFromButton = flow.window.firstResponder

        // Assert
        #expect((first as? NSButton)?.title == SetupCopy.forgotPassword, "\(order)")
        #expect(next === view.trailingButton, "\(order)")
        #expect(fieldsOnlyIsAccount, "Tab went to \(String(describing: fieldsOnly)) of \(order)")
        #expect(toButton === first, "Tab from the password went to \(String(describing: toButton)) of \(order)")
        #expect(fromButton === next, "Tab from Forgot Password? went to \(String(describing: fromButton)) of \(order)")
        #expect(backFromButton === first, "Shift-Tab went to \(String(describing: backFromButton))")
    }

    /// With Keyboard Navigation on, Tab from an account field that reads as a number moves to the region select's
    /// pop-up, though it is borderless as Slack's select is, and the select's box draws its focus.
    @Test func tabReachesTheRegionSelect() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        try flow.type("07700 900123", into: .account)
        let view = flow.controller.pageView
        let account = try #require(view.field(.account))
        let select = try #require(view.column.subviews.lazy.compactMap { $0 as? SetupSelectBox }.first)
        view.keyboardNavigation = { true }

        // Act
        try #require(account.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.insertTab(_:)))
        view.layoutSubtreeIfNeeded()

        // Assert
        #expect(flow.window.firstResponder === select.popUp, "Tab went to \(String(describing: flow.window.firstResponder))")
        #expect(select.look == .focused)
    }

    /// A click on the region pop-up keeps the account field's editing (3.22.5), as a click on the system's pop-up does
    /// with Keyboard Navigation off. The click takes the route NSWindow gives a click in its key window (the view under
    /// the pointer becomes first responder when it accepts the focus, then gets the mouse-down), and the menu's choice
    /// reaches the pop-up's action as it does when the menu closes; the page drawn for the new region keeps the account
    /// field being edited, with its text and caret. The menu's own tracking is not run: a test puts no menu on screen
    /// (docs/TESTING.md 2, lint L26).
    @Test func clickOnTheRegionPopUpKeepsTheAccountFieldEditing() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        try flow.type("07700 900123", into: .account)
        let view = flow.controller.pageView
        view.keyboardNavigation = { false }
        let account = try #require(view.field(.account))
        let popUp = try #require(flow.regionPopUp)
        let caret = account.currentEditor()?.selectedRange
        let centre = popUp.convert(NSPoint(x: popUp.bounds.midX, y: popUp.bounds.midY), to: nil)
        let france = try #require(popUp.itemArray.first { $0.representedObject as? String == "FR" })

        // Act
        let hit = flow.window.contentView?.hitTest(centre)
        let takesFocus = hit?.acceptsFirstResponder == true
        if let hit, takesFocus {
            flow.window.makeFirstResponder(hit)
        }
        popUp.select(france)
        popUp.sendAction(popUp.action, to: popUp.target)
        flow.controller.view.layoutSubtreeIfNeeded()
        let editor = account.currentEditor()

        // Assert
        #expect(caret != nil)
        #expect(hit.map { $0 === popUp || $0.isDescendant(of: popUp) } == true, "the click lands on \(String(describing: hit))")
        #expect(!takesFocus, "the click takes the focus")
        #expect(editor != nil && flow.window.firstResponder === editor, "the focus went to \(String(describing: flow.window.firstResponder))")
        #expect(editor?.selectedRange == caret)
        #expect(account.stringValue == "07700 900123")
        #expect(flow.controller.context.region == PhoneRegion(code: "FR"))
    }

    /// A Tab key press in `window`, with Shift where `shift` says.
    static func tab(in window: NSWindow, shift: Bool) throws -> NSEvent {
        let characters = shift ? "\u{19}" : "\t"
        return try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 48))
    }

    /// A refused texted or emailed code (3.22.12, 3.22.13) shakes its field's box as a wrong password does: Forgot
    /// Password?'s code page turning into "That code isn't right." adds the shake to the code's box.
    @Test func wrongResetCodeShakesItsField() throws {
        // Arrange
        let server = SetupServer(name: "example.org")
        let hosts = ValidationHosts(homeserver: try HomeserverURL(validating: "https://example.org"), identityServer: nil, issuer: nil)
        let session = PasswordResetSession(
            contact: .phone(try PhoneNumber(country: "GB", number: "+44 7700 900123")),
            validation: ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: try EndpointURL("https://example.org/submit")), hosts: hosts,
            interactiveSession: nil)
        let named = SetupContext(serverName: "example.org", values: [.code: "391 044"])
        let entering = SetupResetPages.page(.enteringCode(session, nil), media: .phone, server: server, context: named, mismatch: false)
        let refused = SetupResetPages.page(.enteringCode(session, .wrongCode), media: .phone, server: server, context: named, mismatch: false)
        let view = SetupPageView(page: entering, appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)

        // Act
        view.show(refused)
        view.layoutSubtreeIfNeeded()
        let shakes = view.box(of: .code)?.layer?.animation(forKey: SetupPageView.shakeKey) != nil

        // Assert
        #expect(refused.refusedField == .code)
        #expect(shakes, "the refused code's box did not shake")
        window.close()
    }

    /// A focus the user moved outside the page during a request stays there when the request fails (3.22.13's focus
    /// return takes it only from the page or from nowhere): with "exmaple.org" looking up, the user clicks a field of the
    /// window outside the page, and "Couldn't find a Matrix server…" leaves the editing there instead of pulling it back
    /// to step 1's field.
    @Test func focusOutsideThePageStaysWhenALookupFails() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .failed(.versionsUnreachable(.serverUnavailable(status: 502))) }
        let flow = SetupFlowHarness(script)
        let container = NSView(frame: NSRect(origin: .zero, size: SetupPageView.contentSize))
        let outside = NSTextField(string: "")
        outside.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
        flow.window.contentView = container
        flow.controller.view.frame = container.bounds
        container.addSubview(flow.controller.view)
        container.addSubview(outside)
        try flow.type("exmaple.org", into: .server)

        // Act
        flow.controller.perform(.submitServer)
        flow.draw()
        let busy = flow.controller.pageView.page.isBusy
        flow.window.makeFirstResponder(outside)
        await flow.settle()
        let responder = flow.window.firstResponder

        // Assert
        #expect(busy)
        #expect(flow.controller.pageView.page.notice == .weather(SetupCopy.noServer("exmaple.org"), []))
        #expect(outside.currentEditor() != nil && responder === outside.currentEditor(), "the focus went to \(String(describing: responder))")
    }

    /// The callout of a server whose `.well-known` answered 503: Use Anyway goes on to the server at its own address, and
    /// so does Continue on the same text, so the callout never comes back; Change clears it and selects the field's
    /// text, which stays selected when the page is drawn again.
    @Test func calloutsUseAnywayContinueAndChangeEachMoveOn() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { input in
            if case .url = input { .ready(Self.passwordServer) } else { .prompt(.wellKnownUnavailable(.serverUnavailable(status: 503))) }
        }
        let anyway = SetupFlowHarness(script)
        let again = SetupFlowHarness(script)
        let change = SetupFlowHarness(script)
        for flow in [anyway, again, change] {
            await Self.signedInTo("example.org", flow: flow)
        }
        let callout = anyway.controller.pageView.page.notice

        // Act
        anyway.controller.perform(.useServerAnyway)
        again.controller.perform(.submitServer)
        change.controller.perform(.changeServer)
        for flow in [anyway, again, change] {
            await flow.settle()
        }
        let server = try #require(change.controller.pageView.field(.server))

        // Assert
        #expect(callout == SetupPages.callout(.wellKnownUnavailable(.serverUnavailable(status: 503)), context: anyway.controller.context))
        let address = try HomeserverURL(validating: "https://example.org")
        for flow in [anyway, again] {
            #expect(flow.controller.pageView.page.title == SetupCopy.signInTo("example.org"))
            #expect(flow.backend.calls.filter { if case .discover = $0 { true } else { false } }.last == .discover(.url(address)))
        }
        #expect(change.model.state == .askingServer(nil))
        #expect(change.controller.pageView.page.notice == nil)
        #expect(server.currentEditor()?.selectedRange == NSRange(location: 0, length: 11))
    }

    /// The callout of a `.well-known` that names a homeserver and an `m.identity_server` without `base_url` (DESIGN
    /// 3.22.13): Use Anyway, and Continue on the same text, go on with the delegated homeserver, not the server name's
    /// own address, and with no identity server.
    @Test func useAnywayGoesOnWithTheDelegatedHomeserverWhenOnlyTheIdentityServerLacksItsAddress() async throws {
        // Arrange
        let delegated = try HomeserverURL(validating: "https://matrix-client.example.org")
        var script = ScriptedSignInBackend.Script()
        script.discovery = { input in
            if input == .url(delegated) { .ready(Self.passwordServer) } else { .prompt(.identityServerBaseURLMissing(homeserver: delegated)) }
        }
        let anyway = SetupFlowHarness(script)
        let again = SetupFlowHarness(script)
        for flow in [anyway, again] {
            await Self.signedInTo("example.org", flow: flow)
        }
        let callout = anyway.controller.pageView.page.notice

        // Act
        anyway.controller.perform(.useServerAnyway)
        again.controller.perform(.submitServer)
        for flow in [anyway, again] {
            await flow.settle()
        }

        // Assert
        let change = SetupLink(SetupCopy.change, action: .changeServer)
        #expect(callout == .callout(SetupCopy.settingsUnavailable("example.org"), [SetupLink(SetupCopy.useAnyway, action: .useServerAnyway), change]))
        for flow in [anyway, again] {
            #expect(flow.backend.calls.filter { if case .discover = $0 { true } else { false } }.last == .discover(.url(delegated)))
            #expect(flow.controller.pageView.page.title == SetupCopy.signInTo("example.org"))
        }
    }

    /// A Matrix ID on step 1 gives a method page without the account field, and Continue signs that Matrix ID in with
    /// the password typed.
    @Test func passwordSignInUsesTheMatrixIdStepOneGave() async throws {
        // Arrange
        let session = try AuthFixtures.session(user: "@noor:example.org")
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        script.password = { session }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("@noor:example.org", flow: flow)
        let fields = flow.controller.pageView.page.fields.map(\.id)

        // Act
        flow.controller.edit(.password, text: "secret")
        let continues = flow.controller.pageView.page.footer.trailing?.isEnabled
        flow.controller.perform(.signInWithPassword)
        await flow.settle()

        // Assert
        #expect(fields == [.password])
        #expect(continues == true)
        #expect(flow.backend.calls.contains(.password(.user("@noor:example.org"))))
        #expect(flow.model.state == .signedIn(Self.account))
    }

    /// Create Account… on a v1.18 server that lists only `m.login.sso` opens the server's own page with the sign-up
    /// intent.
    @Test func createAccountTakesTheSingleSignOnRoute() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        let profile = HomeserverProfile(
            baseURL: AuthFixtures.homeserver, identityServer: .none, versions: SupportedVersions(versions: ["v1.18"]),
            auth: .legacy(LoginFlows(flows: [LoginFlow(type: .sso)])))
        script.discovery = { _ in .ready(profile) }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)

        // Act
        flow.controller.perform(.createAccount)
        await flow.settle()

        // Assert
        #expect(flow.backend.calls.last == .singleSignOn(.homeserverChoice, .signUp))
    }

    /// Forgot Password? by email through the window: the address, "Check Your Email" naming it, the new password, "Open
    /// the link in the email first." when the server has not seen the link opened, "Your password was changed.", and
    /// Sign In back on the method page with the address in the account field and the password field empty.
    @Test func forgotPasswordByEmailShowsEveryStep() async throws {
        // Arrange
        let link = ThreePidValidation(sid: "sid-1", clientSecret: "secret", submitURL: nil)
        let kept = PasswordResetSession(
            contact: .email("noor@example.org"), validation: link, hosts: ValidationHosts(Self.passwordServer), interactiveSession: try UIASessionID("uia-1"))
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        script.resetRequest = { contact, hosts in .sent(PasswordResetSession(contact: contact, validation: link, hosts: hosts, interactiveSession: nil)) }
        script.reset = { session in session.interactiveSession == nil ? .awaitingValidation(kept) : .changed }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        flow.controller.edit(.password, text: "old")
        var titles: [String] = []

        // Act
        flow.controller.perform(.forgotPassword)
        titles.append(flow.controller.pageView.page.title)
        flow.controller.edit(.resetContact, text: "noor@example.org")
        flow.controller.perform(.requestReset)
        await flow.settle()
        let checkEmail = flow.controller.pageView.page
        flow.controller.perform(.submitResetCode)
        await flow.settle()
        titles.append(flow.controller.pageView.page.title)
        flow.controller.edit(.newPassword, text: Self.strongPassword)
        flow.controller.edit(.verifyPassword, text: Self.strongPassword)
        flow.controller.perform(.resetPassword)
        await flow.settle()
        let early = flow.controller.pageView.page.notice
        flow.controller.perform(.resetPassword)
        await flow.settle()
        titles.append(flow.controller.pageView.page.title)
        flow.controller.perform(.signInAfterReset)
        await flow.settle()

        // Assert
        #expect(checkEmail.title == SetupCopy.checkEmail)
        #expect(checkEmail.body?.words == SetupCopy.sentLink("example.org", to: "noor@example.org"))
        #expect(titles == [SetupCopy.resetTitle, SetupCopy.newPasswordTitle, SetupCopy.passwordChanged])
        #expect(early == .weather(SetupCopy.openLinkFirst, []))
        #expect(flow.controller.pageView.page.title == SetupCopy.signInTo("example.org"))
        #expect(flow.controller.pageView.field(.account)?.stringValue == "noor@example.org")
        #expect(flow.controller.pageView.field(.password)?.stringValue == "")
        #expect(flow.backend.calls.filter { $0 == .reset(Self.strongPassword, .signOut) }.count == 2)
    }

    /// A final reset refusal displays one Back action and removes the withdrawn offer from that server's method page.
    @Test func withdrawnResetLeavesOnlyBackAndDoesNotOfferItAgain() async throws {
        // Arrange
        let validation = ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: nil)
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: validation, hosts: hosts, interactiveSession: nil))
        }
        script.reset = { _ in .notOffered }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)

        // Act
        flow.controller.perform(.forgotPassword)
        flow.controller.edit(.resetContact, text: "noor@example.org")
        flow.controller.perform(.requestReset)
        await flow.settle()
        flow.controller.perform(.submitResetCode)
        flow.controller.edit(.newPassword, text: Self.strongPassword)
        flow.controller.edit(.verifyPassword, text: Self.strongPassword)
        flow.controller.perform(.resetPassword)
        await flow.settle()
        let fallback = flow.controller.pageView.page
        flow.controller.perform(.back)
        await flow.settle()
        let methods = flow.controller.pageView.page

        // Assert
        #expect(fallback.notice == .weather(SetupCopy.resetNotOffered("example.org"), []))
        #expect(fallback.fields.isEmpty)
        #expect(fallback.footer.leading?.action == .back && fallback.footer.trailing == nil)
        #expect(methods.title == SetupCopy.signInTo("example.org"))
        #expect(!methods.parts.contains { part in
            if case .trailingLink(let link) = part {
                return link.action == .forgotPassword
            }
            return false
        })
        #expect(flow.backend.calls.filter { $0 == .reset(Self.strongPassword, .signOut) }.count == 1)
    }

    /// The Create Account page keeps the user name field being edited, registers what was typed, and Back leaves
    /// registration; Continue is pressable before anything is typed, as Slack's sign-up button is.
    @Test func createAccountPageRegistersWhatWasTypedAndBackLeaves() async throws {
        // Arrange
        let backend = ScriptedSignInBackend(ScriptedSignInBackend.Script())
        let model = RegistrationModel(
            backend: backend, accounts: ScriptedAccountCompletion(.success(Self.account)), hosts: AuthFixtures.hosts, stages: UIAStageModel(time: ManualTimeSource().timeSource),
            deviceName: "Fabric")
        var left = 0
        let controller = SetupRegistrationController(model: model, server: "example.org", appIcon: nil, options: .fixed(.standard)) { left += 1 }
        let window = SetupFlowHarness.window(showing: controller.view)
        let name = try #require(controller.pageView.field(.userName))
        controller.pageView.onEdit(.newPassword, Self.strongPassword)
        controller.pageView.onEdit(.verifyPassword, Self.strongPassword)
        let continuesBefore = controller.pageView.page.footer.trailing?.isEnabled
        window.makeFirstResponder(name)

        // Act
        try SetupFlowHarness.type("noor", into: name, laying: controller.view)
        let editing = name.currentEditor() != nil
        let continues = controller.pageView.page.footer.trailing?.isEnabled
        controller.perform(.register)
        await model.settled()
        controller.perform(.back)

        // Assert
        #expect(continuesBefore == true)
        #expect(editing)
        #expect(continues == true)
        #expect(backend.calls.contains(.register("noor")))
        #expect(left == 1)
        window.close()
    }
}

extension SetupFlowControllerTests {
    /// Create Account's Continue stays pressable over empty fields (Slack's sign-up page, `states/003`): over an empty
    /// user name it registers nothing and refuses the user name's field; with a name but no password it refuses the new
    /// password's field; each refusal sits under the field it concerns.
    @Test func createAccountContinueOverEmptyFieldsAsksForThem() async throws {
        // Arrange
        let backend = ScriptedSignInBackend(ScriptedSignInBackend.Script())
        let model = RegistrationModel(
            backend: backend, accounts: ScriptedAccountCompletion(.success(Self.account)), hosts: AuthFixtures.hosts, stages: UIAStageModel(time: ManualTimeSource().timeSource),
            deviceName: "Fabric")
        let controller = SetupRegistrationController(model: model, server: "example.org", appIcon: nil, options: .fixed(.standard)) {}
        let window = SetupFlowHarness.window(showing: controller.view)
        let pressable = controller.pageView.trailingButton?.isEnabled

        // Act
        controller.perform(.register)
        await model.settled()
        controller.view.layoutSubtreeIfNeeded()
        let noName = controller.pageView.page
        controller.pageView.onEdit(.userName, "noor")
        controller.perform(.register)
        await model.settled()
        controller.view.layoutSubtreeIfNeeded()
        let noPassword = controller.pageView.page

        // Assert
        #expect(pressable == true)
        #expect(noName.notice == .refusal(AuthCopy.registrationProblem(.nameEmpty)) && noName.refusedField == .userName, "\(Self.kinds(noName))")
        #expect(noPassword.notice == .refusal(AuthCopy.registrationProblem(.passwordEmpty)) && noPassword.refusedField == .newPassword, "\(Self.kinds(noPassword))")
        #expect(!backend.calls.contains { if case .register = $0 { true } else { false } }, "\(backend.calls)")
        window.close()
    }
}

/// A setup flow over a scripted sign-in, in a window of the setup window's size.
@MainActor
final class SetupFlowHarness {
    /// The sign-in model.
    let model: SignInModel
    /// What the model asked the backend.
    let backend: ScriptedSignInBackend
    /// The controller under test.
    let controller: SetupFlowController
    /// The window it is in.
    let window: NSWindow

    /// A flow over `script` whose region pop-up starts at `region`.
    init(_ script: ScriptedSignInBackend.Script, region: PhoneRegion? = PhoneRegion(code: "GB")) {
        backend = ScriptedSignInBackend(script)
        model = SignInModel(
            backend: backend, accounts: ScriptedAccountCompletion(.success(SetupFlowControllerTests.account)), deviceName: nil,
            time: ManualTimeSource().timeSource, region: region)
        controller = SetupFlowController(model: model, appIcon: nil, options: .fixed(.standard))
        window = Self.window(showing: controller.view)
    }

    /// A window of the setup window's size whose content is `view`, laid out.
    static func window(showing view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: SetupPageView.contentSize), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return window
    }

    /// Waits for what the model and the reset run, then draws the page of the state they ended in, as the next layout
    /// pass does.
    func settle() async {
        await model.settled()
        await controller.reset?.settled()
        controller.refresh()
        controller.view.layoutSubtreeIfNeeded()
    }

    /// Draws the page of the model's state now, as the next layout pass does while a request still runs.
    func draw() {
        controller.refresh()
        controller.view.layoutSubtreeIfNeeded()
    }

    /// The region pop-up the page shows, in its Slack select.
    var regionPopUp: NSPopUpButton? {
        controller.pageView.column.subviews.lazy.compactMap { ($0 as? SetupSelectBox)?.popUp }.first
    }

    /// Types `text` into the page's field `id`, focusing it first when it is not being edited.
    func type(_ text: String, into id: SetupFieldID) throws {
        let field = try #require(controller.pageView.field(id))
        if field.currentEditor() == nil {
            window.makeFirstResponder(field)
        }
        try Self.type(text, into: field, laying: controller.view)
    }

    /// Types `text` into `field`, which is being edited, a character at a time through its field editor as the keyboard
    /// does, laying `view` out after each.
    static func type(_ text: String, into field: NSTextField, laying view: NSView) throws {
        for character in text {
            let editor = try #require(field.currentEditor() as? NSTextView, "the field stopped being edited before \(character)")
            editor.insertText(String(character), replacementRange: editor.selectedRange())
            view.layoutSubtreeIfNeeded()
        }
    }
}
