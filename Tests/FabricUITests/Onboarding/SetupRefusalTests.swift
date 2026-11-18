import AppKit
import FabricAPI
import FabricCore
import FabricPresentation
import FabricTestTime
import Testing

@testable import FabricAccount
@testable import FabricUI

/// The setup window's refusals of input over the production models (DESIGN 3.22.6, 3.22.8, 3.22.12, 3.22.13): which
/// refusals shake their field, which go when the field is typed into, what Continue over a cleared password says after
/// a wrong one, and the phone-only reset's empty number.
extension SetupFlowControllerTests {
    /// Only the server's verdict on a password or a texted code shakes its field (3.22.12, 3.22.13): Continue over an
    /// empty password says "Enter your password." without a shake, and so does an empty texted code; the same page view
    /// turning into the wrong password does shake, so it is one that can. Each shake is read in the layout that adds it,
    /// before a turn of the run loop could end it.
    @Test func onlyAWrongPasswordOrCodeShakes() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        try flow.type("noor", into: .account)
        let session = PasswordResetSession(
            contact: .phone(try PhoneNumber(country: "GB", number: "+44 7700 900123")),
            validation: ThreePidValidation(sid: "sid", clientSecret: "secret", submitURL: try EndpointURL("https://example.org/submit")), hosts: AuthFixtures.hosts,
            interactiveSession: nil)
        let server = SetupServer(name: "example.org")
        let entering = SetupResetPages.page(.enteringCode(session, nil), media: .phone, server: server, context: SetupPagesTests.named, mismatch: false)
        let emptyCode = SetupResetPages.page(.enteringCode(session, .codeUnusable(.empty)), media: .phone, server: server, context: SetupPagesTests.named, mismatch: false)
        let codeView = SetupPageView(page: entering, appIcon: nil, options: .fixed(.standard))
        let codeWindow = SetupFlowHarness.window(showing: codeView)

        // Act
        flow.controller.perform(.signInWithPassword)
        flow.draw()
        let empty = flow.controller.pageView.page.notice
        let emptyShakes = Self.shakes(flow.controller.pageView, .password)
        codeView.show(emptyCode)
        codeView.layoutSubtreeIfNeeded()
        let emptyCodeShakes = Self.shakes(codeView, .code)
        var typed = flow.controller.context
        typed.unfilled = nil
        typed.values[.password] = "secret"
        flow.controller.pageView.show(SetupPages.page(for: .choosing(SignInOptions(Self.passwordServer), .wrongCredentials), context: typed))
        flow.controller.pageView.layoutSubtreeIfNeeded()
        let wrong = flow.controller.pageView.page.notice
        let wrongShakes = Self.shakes(flow.controller.pageView, .password)

        // Assert
        #expect(empty == .refusal(SetupCopy.enterPassword), "\(String(describing: empty))")
        #expect(!emptyShakes, "the empty password's field shook")
        #expect(emptyCode.notice == .refusal(AuthCopy.validationCodeProblem(.empty)))
        #expect(!emptyCodeShakes, "the empty code's field shook")
        #expect(wrong == .refusal(SetupCopy.wrongAccountOrPassword), "\(String(describing: wrong))")
        #expect(wrongShakes, "the wrong password's field did not shake")
        codeWindow.close()
    }

    /// Whether the box of field `id` of `view` carries the shake now.
    static func shakes(_ view: SetupPageView, _ id: SetupFieldID) -> Bool {
        view.box(of: id)?.layer?.animation(forKey: SetupPageView.shakeKey) != nil
    }

    /// A page moves as the display settings it was given say, and follows them when they change: built under Reduce
    /// Motion, a wrong password does not shake its field; once the same source turns Reduce Motion off, the next wrong
    /// password does. The page never reads this Mac's settings on its own.
    @Test func aPageShakesAsItsDisplaySettingsSay() throws {
        // Arrange
        let typed = SetupContext(serverName: "example.org", values: [.server: "example.org", .account: "noor", .password: "secret"])
        let methods = SetupPages.page(for: .choosing(SignInOptions(Self.passwordServer), nil), context: typed)
        let refused = SetupPages.page(for: .choosing(SignInOptions(Self.passwordServer), .wrongCredentials), context: typed)
        let source = DisplayOptionsSource.fixed(DisplayOptions(motion: .reduced))
        let view = SetupPageView(page: methods, appIcon: nil, options: source)
        let window = SetupFlowHarness.window(showing: view)

        // Act
        let builtUnder = view.motion
        view.show(refused)
        view.layoutSubtreeIfNeeded()
        let reducedShakes = Self.shakes(view, .password)
        view.show(methods)
        view.layoutSubtreeIfNeeded()
        source.set(.standard)
        let followed = view.motion
        view.show(refused)
        view.layoutSubtreeIfNeeded()
        let standardShakes = Self.shakes(view, .password)

        // Assert
        #expect(builtUnder == .reduced)
        #expect(!reducedShakes, "the field shook under Reduce Motion")
        #expect(followed == .standard)
        #expect(standardShakes, "the field did not shake once Reduce Motion was off")
        window.close()
    }

    /// Create Account's "Enter a user name." and "Enter a password." go as soon as the field they ask for is typed
    /// into, as the sign-in page's empty-field refusals do; nothing is registered.
    @Test func createAccountEmptyFieldRefusalsGoWhenTyped() async throws {
        // Arrange
        let backend = ScriptedSignInBackend(ScriptedSignInBackend.Script())
        let model = RegistrationModel(
            backend: backend, accounts: ScriptedAccountCompletion(.success(Self.account)), hosts: AuthFixtures.hosts, stages: UIAStageModel(time: ManualTimeSource().timeSource),
            deviceName: "Fabric")
        let controller = SetupRegistrationController(model: model, server: "example.org", appIcon: nil, options: .fixed(.standard)) {}
        let window = SetupFlowHarness.window(showing: controller.view)
        let name = try #require(controller.pageView.field(.userName))
        let password = try #require(controller.pageView.field(.newPassword))

        // Act
        controller.perform(.register)
        await model.settled()
        controller.view.layoutSubtreeIfNeeded()
        let noName = controller.pageView.page.notice
        window.makeFirstResponder(name)
        try SetupFlowHarness.type("n", into: name, laying: controller.view)
        let typedName = controller.pageView.page.notice
        controller.perform(.register)
        await model.settled()
        controller.view.layoutSubtreeIfNeeded()
        let noPassword = controller.pageView.page.notice
        window.makeFirstResponder(password)
        try SetupFlowHarness.type("x", into: password, laying: controller.view)
        let typedPassword = controller.pageView.page.notice

        // Assert
        #expect(noName == .refusal(AuthCopy.registrationProblem(.nameEmpty)), "\(String(describing: noName))")
        #expect(typedName == nil, "\(String(describing: typedName))")
        #expect(noPassword == .refusal(AuthCopy.registrationProblem(.passwordEmpty)), "\(String(describing: noPassword))")
        #expect(typedPassword == nil, "\(String(describing: typedPassword))")
        #expect(!backend.calls.contains { if case .register = $0 { true } else { false } }, "\(backend.calls)")
        window.close()
    }

    /// After "The account or password is incorrect.", Continue over the cleared password says "Enter your password."
    /// under the field and gives the field the focus back; the old sentence does not come back once the user types, and
    /// nothing more is sent. The page says so whatever the model still holds: an empty field Continue found outranks the
    /// last attempt's refusal.
    @Test func continueOverAClearedPasswordAfterAWrongOneAsksForIt() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        script.password = { () async throws(SignInFailure) -> SignedInSession in throw .wrongCredentials }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        try flow.type("noor", into: .account)
        try flow.type("secret", into: .password)
        flow.controller.perform(.signInWithPassword)
        await flow.settle()
        let wrong = flow.controller.pageView.page.notice
        let password = try #require(flow.controller.pageView.field(.password))
        let editor = try #require(password.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.deleteBackward(nil)
        try #require(flow.controller.context.values[.password] == "", "the password was not cleared")
        flow.window.makeFirstResponder(nil)
        let calls = flow.backend.calls.count
        var unfilled = flow.controller.context
        unfilled.unfilled = .password
        let options = SignInOptions(Self.passwordServer)

        // Act
        flow.controller.perform(.signInWithPassword)
        flow.draw()
        let asked = flow.controller.pageView.page
        let focused = password.currentEditor() != nil && flow.window.firstResponder === password.currentEditor()
        try SetupFlowHarness.type("n", into: password, laying: flow.controller.view)
        let typing = flow.controller.pageView.page.notice
        let stale = SetupPages.page(for: .choosing(options, .wrongCredentials), context: unfilled)

        // Assert
        #expect(wrong == .refusal(SetupCopy.wrongAccountOrPassword), "\(String(describing: wrong))")
        #expect(asked.notice == .refusal(SetupCopy.enterPassword) && asked.refusedField == .password, "\(String(describing: asked.notice))")
        #expect(focused, "the focus is on \(String(describing: flow.window.firstResponder))")
        #expect(typing == nil, "\(String(describing: typing))")
        #expect(flow.backend.calls.count == calls, "\(flow.backend.calls)")
        #expect(stale.notice == .refusal(SetupCopy.enterPassword) && stale.refusedField == .password, "\(SetupPagesTests.kinds(stale))")
    }

    /// Forgot Password? asks for an email address or a phone number, since nothing a signed-out client may read says
    /// which the server resets by: the field takes either, the region pop-up joins it once what is typed reads as a
    /// number, and Continue over the field emptied again sends nothing and refuses the field.
    @Test func resetAsksForAnEmailAddressOrAPhoneNumber() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(Self.passwordServer) }
        let flow = SetupFlowHarness(script)
        await Self.signedInTo("example.org", flow: flow)
        flow.controller.perform(.forgotPassword)
        let contact = flow.controller.pageView.page

        // Act
        flow.controller.edit(.resetContact, text: "07700 900123")
        let number = flow.controller.pageView.page
        flow.controller.edit(.resetContact, text: "")
        flow.controller.perform(.requestReset)
        let refused = flow.controller.pageView.page

        // Assert
        #expect(contact.title == SetupCopy.resetTitle && !SetupPagesTests.kinds(contact).contains("region"), "\(SetupPagesTests.kinds(contact))")
        #expect(SetupPagesTests.kinds(number).contains("region"), "\(SetupPagesTests.kinds(number))")
        #expect(refused.notice == .refusal(SetupCopy.enterEmail) && refused.refusedField == .resetContact, "\(String(describing: refused.notice))")
        #expect(!flow.backend.calls.contains { if case .resetRequest = $0 { true } else { false } }, "\(flow.backend.calls)")
    }
}
