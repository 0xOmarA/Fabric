import FabricAPI
import FabricAccount
import FabricCore
import Foundation
import Testing

/// The reader of legacy SSO callbacks (sso_login.md, security considerations 1 and 2): only a callback on the
/// channel's SSO path that names the waiting attempt exactly once and carries exactly one non-empty `loginToken`
/// yields a token; everything else anything on the Mac could open with Fabric's scheme yields none.
struct SSOCallbackTests {
    /// The attempt's own callback, with the items in either order, yields its token.
    @Test func callbackOfTheAttemptYieldsItsLoginToken() throws {
        // Arrange
        let scheme = Channel.tests.bundleIdentifier
        let attempt = SSOAttemptIdentifier.random()
        let callbacks = [
            "\(scheme):/sso/callback?attempt=\(attempt.text)&loginToken=token-1",
            "\(scheme):/sso/callback?loginToken=token-1&attempt=\(attempt.text)",
        ]

        // Act
        let tokens = try callbacks.map { SSOCallback.loginToken(in: try #require(URL(string: $0)), for: attempt, channel: .tests) }

        // Assert
        #expect(tokens == ["token-1", "token-1"])
    }

    /// Callbacks that are not the attempt's yield no token: no identifier, another attempt's, the identifier twice,
    /// another path, another channel's scheme, a path that merely starts with the SSO path, and a missing, empty or
    /// repeated `loginToken`.
    @Test func callbackThatIsNotTheAttemptsYieldsNoToken() throws {
        // Arrange
        let scheme = Channel.tests.bundleIdentifier
        let attempt = SSOAttemptIdentifier.random()
        let other = SSOAttemptIdentifier.random()
        let id = attempt.text
        let callbacks = [
            "\(scheme):/sso/callback?loginToken=token-1",
            "\(scheme):/sso/callback?attempt=\(other.text)&loginToken=token-1",
            "\(scheme):/sso/callback?attempt=&loginToken=token-1",
            "\(scheme):/sso/callback?attempt=\(id)&attempt=\(id)&loginToken=token-1",
            "\(scheme):/sso/callback?attempt=\(id)&attempt=\(other.text)&loginToken=token-1",
            "\(scheme):/oauth/callback?attempt=\(id)&loginToken=token-1",
            // The real channels' schemes, on purpose: a callback of the release or development identity is never this
            // channel's.
            "app.fabric.mac:/sso/callback?attempt=\(id)&loginToken=token-1",
            "app.fabric.mac.dev:/sso/callback?attempt=\(id)&loginToken=token-1",
            "\(scheme):/sso/callbacks?attempt=\(id)&loginToken=token-1",
            "\(scheme):/sso/callback/x?attempt=\(id)&loginToken=token-1",
            "\(scheme):/sso/callback?attempt=\(id)",
            "\(scheme):/sso/callback?attempt=\(id)&loginToken=",
            "\(scheme):/sso/callback?attempt=\(id)&loginToken=token-1&loginToken=token-2",
            "\(scheme):/sso/callback#attempt=\(id)&loginToken=token-1",
        ]

        // Act
        let tokens = try callbacks.map { SSOCallback.loginToken(in: try #require(URL(string: $0)), for: attempt, channel: .tests) }

        // Assert
        #expect(tokens == Array(repeating: nil, count: callbacks.count))
    }

    /// The attempt's `redirectUrl` is the channel's SSO callback naming the identifier, and identifiers are 32
    /// URL-safe characters (192 bits) that differ between attempts.
    @Test func redirectNamesAFreshIdentifierOfTheAttempt() {
        // Arrange
        let attempts = (0..<100).map { _ in SSOAttemptIdentifier.random() }

        // Act
        let redirect = OAuthRedirect.ssoCallback(channel: .tests, attempt: attempts[0])

        // Assert
        #expect(redirect == "\(Channel.tests.bundleIdentifier):/sso/callback?attempt=\(attempts[0].text)")
        #expect(Set(attempts).count == 100)
        #expect(attempts.allSatisfy { $0.text.count == 32 })
        #expect(attempts.allSatisfy { $0.text.utf8.allSatisfy { Self.urlSafe.contains($0) } })
    }

    /// The URL-safe alphabet `A-Z a-z 0-9 - _`.
    private static let urlSafe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)
}
