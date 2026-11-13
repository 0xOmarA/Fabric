import FabricCore
import FabricNet
import Foundation
import Testing

/// `LoopbackPageFetcher`, the HTTP of a suite bundle's loopback browser: it loads loopback addresses only, so the stand-in
/// for the system browser session can never reach a real identity provider.
struct LoopbackPageFetcherTests {
    /// Loopback hosts over http or https are loopback; every other host, scheme or a missing host is not.
    @Test func onlyLoopbackHostsCount() {
        // Arrange
        let addresses = [
            "http://127.0.0.1:8008/_matrix/client/v3/login/sso/redirect", "https://localhost/authorize", "http://[::1]:9000/",
            "https://accounts.example.invalid/o/oauth2/v2/auth", "http://127.0.0.1.example.invalid/", "\(Channel.tests.bundleIdentifier):/sso/callback",
            "file:///etc/hosts",
        ]

        // Act
        let loopback = addresses.compactMap(URL.init(string:)).map(LoopbackPageFetcher.isLoopback)

        // Assert
        #expect(loopback == [true, true, true, false, false, false, false])
    }

    /// A request to a host off the Mac is refused before anything is sent. The host is a reserved `.invalid` name (RFC
    /// 6761), so even a broken check reaches no one.
    @Test func aRequestOffTheMacIsRefused() async throws {
        // Arrange
        let fetcher = LoopbackPageFetcher()
        let request = URLRequest(url: try #require(URL(string: "https://identity-provider.example.invalid/authorize")))

        // Act
        let fetched = await fetcher.fetch(request)

        // Assert
        #expect(fetched == .refused)
    }
}
