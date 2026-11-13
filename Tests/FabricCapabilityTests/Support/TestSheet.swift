import FabricAccount
import FabricUI
import Foundation

/// The system browser sheet of a capability test that signs in through the browser: the one part of the app the test
/// replaces, `ASWebAuthenticationSession`. It records each session the app opens and ends the open one when the test
/// says, as the system ends it: with the callback the page redirected to (`returnCallback`), or closed by the person
/// (`close`). What happens inside the sheet is the test's `StandInBrowser`, which loads the address the app asked the
/// sheet to open against the real homeserver and the stand-in identity provider.
///
/// The authenticator over it (`SystemWebAuthenticator`) is the shipping one, so the one-session rule, the result
/// mapping and the hand-over of a callback that arrives as an opened URL are the app's own.
///
/// ```swift
/// let sheet = TestSheet()
/// let app = try await scenario.launchApp(sheet: sheet)
/// let landing = try await browser.run(try sheet.openAddress(), choosing: .account(ada))
/// await app.act { sheet.returnCallback(url) }
/// ```
@MainActor
final class TestSheet: WebAuthSessionStarting {
    /// Every session the app asked to open, in order.
    private(set) var opened: [WebAuthRequest] = []
    /// How often the app closed its sheet itself.
    private(set) var closedByApp = 0
    /// Ends the open session; `nil` when none is open.
    private var ending: (@MainActor (WebAuthSessionEnd) -> Void)?

    /// A sheet that has opened nothing.
    init() {}

    /// Whether a session is open.
    var isOpen: Bool {
        ending != nil
    }

    /// The address the open session shows.
    func openAddress() throws -> URL {
        guard isOpen, let request = opened.last else {
            throw TestSheetFailure.nothingOpen(opened: opened.count)
        }
        return request.url
    }

    /// Opens `request`: always presentable.
    func start(_ request: WebAuthRequest, ended: @escaping @MainActor (WebAuthSessionEnd) -> Void) -> Bool {
        opened.append(request)
        ending = ended
        return true
    }

    /// The app closes the open sheet; the system reports nothing more.
    func cancel() {
        closedByApp += 1
        ending = nil
    }

    /// The page redirected to `callback`, an address of the session's callback scheme: the sheet closes and hands it over.
    func returnCallback(_ callback: URL) {
        finish(.callback(callback))
    }

    /// The person closed the sheet (`canceledLogin`).
    func close() {
        finish(.closedByUser)
    }

    /// Ends the open session with `end`.
    private func finish(_ end: WebAuthSessionEnd) {
        let ended = ending
        ending = nil
        ended?(end)
    }
}

/// A test asked the sheet for something it does not show.
enum TestSheetFailure: Error {
    /// No session is open; `opened` sessions were opened in all.
    case nothingOpen(opened: Int)
}
