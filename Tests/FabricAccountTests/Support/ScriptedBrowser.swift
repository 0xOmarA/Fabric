import FabricAccount
import Foundation

/// A `WebAuthenticator` whose sessions end as a test scripts them, recording every request it was asked to
/// present: the stand-in for the system browser sheet in the sign-in unit tests.
@MainActor
final class ScriptedBrowser: WebAuthenticator {
    /// The requests presented so far.
    private(set) var presented: [WebAuthRequest] = []
    /// Builds the end of the n-th session (0-based) from its request.
    private let ending: @MainActor (WebAuthRequest, Int) -> Result<WebAuthResult, WebAuthFailure>

    /// A browser that ends each session as `ending` says.
    init(ending: @escaping @MainActor (WebAuthRequest, Int) -> Result<WebAuthResult, WebAuthFailure>) {
        self.ending = ending
    }

    /// Records the request and ends the session as scripted.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        let index = presented.count
        presented.append(request)
        return try ending(request, index).get()
    }

    /// The query value `name` of a presented URL.
    nonisolated static func query(_ name: String, of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}
