import Foundation
import Testing

/// The headless browser's cookie jar judges a cookie's lifetime from the `Set-Cookie` attributes against the answer's
/// own `Date` (ES 1.13.4, docs/TESTING.md rule 2): no clock of this machine is read, so a cookie lives or ends the same
/// way whenever the test runs. Scripted header fields, no server.
@Suite
struct HeadlessBrowserCookieTests {
    /// Where the scripted answers came from.
    private static let page = URL(string: "http://127.0.0.1:8448/_tuwunel/oidc/native")

    /// A cookie set with `Max-Age=0` and no `Expires` ends with the answer, so no request carries it.
    @Test func maxAgeZeroDropsTheCookie() throws {
        // Arrange
        let jar = CookieJar()
        let url = try #require(Self.page)

        // Act
        jar.store(fields: ["Set-Cookie": "grant=abc; Path=/; Max-Age=0", "Date": "Wed, 21 Oct 2015 07:28:00 GMT"], for: url)

        // Assert
        #expect(jar.header(for: url) == nil)
    }

    /// A cookie whose `Expires` is before the answer's `Date` ends with the answer, although the date is long past
    /// either way on this machine's clock.
    @Test func expiresBeforeTheAnswersDateDropsTheCookie() throws {
        // Arrange
        let jar = CookieJar()
        let url = try #require(Self.page)

        // Act
        jar.store(
            fields: ["Set-Cookie": "grant=abc; Path=/; Expires=Wed, 21 Oct 2015 07:27:59 GMT", "Date": "Wed, 21 Oct 2015 07:28:00 GMT"],
            for: url)

        // Assert
        #expect(jar.header(for: url) == nil)
    }

    /// A cookie whose `Expires` is after the answer's `Date` is kept and sent, although that instant is years before
    /// this machine's clock: only the answer's own `Date` decides.
    @Test func expiresAfterTheAnswersDateKeepsTheCookie() throws {
        // Arrange
        let jar = CookieJar()
        let url = try #require(Self.page)

        // Act
        jar.store(
            fields: ["Set-Cookie": "grant=abc; Path=/; Expires=Wed, 21 Oct 2015 07:28:01 GMT", "Date": "Wed, 21 Oct 2015 07:28:00 GMT"],
            for: url)

        // Assert
        #expect(jar.header(for: url) == "grant=abc")
    }
}
