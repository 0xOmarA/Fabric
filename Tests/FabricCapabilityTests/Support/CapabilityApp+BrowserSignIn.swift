import AppKit
import FabricAccount
import FabricAppRole
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricUI
import Foundation

/// Signing in through the system browser sheet, as the person does: the server's address typed on the sign-in page and
/// Continue, a method button pressed on the methods page the server's answers drew, then the sheet (`TestSheet`), whose
/// pages the test's `StandInBrowser` goes through.
extension CapabilityApp {
    /// The sign-in window's pages, once the window shows them.
    func signInFlow() async throws -> SetupFlowController {
        let composition = composition
        let milestones = milestones
        try await settle("the sign-in form") { milestones.contains("firstFrame") && composition.signIn != nil }
        guard let flow = composition.signIn?.controller.form as? SetupFlowController else {
            throw CapabilityFailure.noSignInForm
        }
        return flow
    }

    /// Types the app's homeserver into the sign-in page's field and presses Continue, and settles until the methods page
    /// shows; returns the pages.
    func continueToMethods() async throws -> SetupFlowController {
        let flow = try await signInFlow()
        let address = listener.url.absoluteString
        await act {
            flow.edit(.server, text: address)
            flow.perform(.submitServer)
        }
        try await settle("the server's sign-in methods") {
            if case .choosing = flow.model.state { true } else { false }
        }
        return flow
    }

    /// The page the window draws now: its method buttons, fields and links.
    func drawnPage(of flow: SetupFlowController) async -> SetupPage {
        await act { flow.view.layoutSubtreeIfNeeded() }
        return flow.pageView.page
    }

    /// The method buttons the page draws, in order.
    func methodButtons(of flow: SetupFlowController) async -> [SetupMethod] {
        await drawnPage(of: flow).parts.compactMap { part in
            if case .method(let method) = part { method } else { nil }
        }
    }

    /// Presses the method button titled `title` and settles until the sheet shows the address the app asked it to open.
    func press(_ title: String, on flow: SetupFlowController, sheet: TestSheet) async throws {
        try await press(title, where: { $0.title == title }, on: flow, sheet: sheet)
    }

    /// Presses the OAuth method button ("Continue with <server>") and settles until the sheet shows the authorisation
    /// address.
    func pressOAuth(on flow: SetupFlowController, sheet: TestSheet) async throws {
        try await press("Continue with the server", where: { $0.action == .continueWithOAuth }, on: flow, sheet: sheet)
    }

    /// Presses the first method button `matches` takes, named `what` in a failure.
    private func press(
        _ what: String, where matches: (SetupMethod) -> Bool, on flow: SetupFlowController, sheet: TestSheet
    ) async throws {
        guard let method = await methodButtons(of: flow).first(where: matches) else {
            throw BrowserSignInFailure.noButton(what, shown: await methodButtons(of: flow).map(\.title))
        }
        let opened = sheet.opened.count
        await act { flow.perform(method.action) }
        try await settle("the browser sheet for \(what)") { sheet.isOpen && sheet.opened.count > opened }
    }

    /// Settles until the window shows a session and the runtime owns its account, which happens once the server's
    /// session became an account; returns it.
    func signedInSession() async throws -> AccountSession {
        let composition = composition
        try await settle("the signed-in account's session") { composition.window?.session != nil }
        guard let session = composition.window?.session, let coordinator = composition.process?.runtime.coordinator else {
            throw CapabilityFailure.notSignedIn("no session")
        }
        let key = session.surface.account.key
        try await settle("the runtime owns the account", untilAsync: { await coordinator.runtime(of: key) != nil })
        return session
    }

    /// Whether the sign-in waits on the methods page, as it does before a method was chosen and after one ended without a
    /// session; the notice it shows, if any.
    func methodsShown(by flow: SetupFlowController) -> MethodsShown? {
        if case .choosing(_, let notice) = flow.model.state {
            return MethodsShown(notice: notice)
        }
        return nil
    }
}

/// The methods page shown again, with the notice of the attempt that ended, if any.
struct MethodsShown: Equatable {
    /// The notice.
    let notice: SignInNotice?
}

/// A browser sign-in step found the app somewhere else than the test expected.
enum BrowserSignInFailure: Error {
    /// The methods page draws no button titled this; it draws `shown`.
    case noButton(String, shown: [String])
    /// The browser did not end on an app callback.
    case noCallback(BrowserLanding)
}

extension BrowserLanding {
    /// The callback the flow redirected to; a test that expected one and got a page fails.
    func callback() throws -> URL {
        guard case .callback(let url) = self else {
            throw BrowserSignInFailure.noCallback(self)
        }
        return url
    }
}
