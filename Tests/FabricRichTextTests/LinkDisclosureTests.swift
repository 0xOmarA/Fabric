import FabricCore
import Testing

@testable import FabricRichText

/// Whether a link's visible text tells the truth about where it goes (ES 1.7.4): a text that is itself an address, or
/// reads as a host name, and is not plainly the destination's host marks the link, so opening it asks first. Hosts are
/// compared after normalising (case, a trailing dot, Punycode read in both forms, percent-encoding, full-width letters,
/// `www.`); a host holding a right-to-left override or an invisible character, or a label that mixes scripts, never
/// counts as the shown host.
@Suite
struct LinkDisclosureTests {
    /// One link of the table: the text it shows, where it goes, and whether opening it must ask.
    struct Case: CustomTestStringConvertible, Sendable {
        /// The visible text.
        let text: String
        /// The `href`.
        let href: String
        /// Whether the link is marked.
        let differs: Bool
        /// The label of the case.
        var testDescription: String { "\(text) → \(href)" }
    }

    /// The table: look-alikes that must ask, and spellings of one host that must not.
    static let cases: [Case] = [
        // Another host behind an address.
        Case(text: "https://yourbank.com", href: "https://evil.example/login", differs: true),
        Case(text: "yourbank.com", href: "https://evil.example/login", differs: true),
        Case(text: "www.yourbank.com/login", href: "https://evil.example/login", differs: true),
        Case(text: "yourbank.com.", href: "https://yourbank.com.evil.example/", differs: true),
        Case(text: "https://yourbank.com@evil.example/", href: "https://yourbank.com/", differs: true),
        Case(text: "https://yourbank.com", href: "mailto:me@evil.example", differs: true),
        // The same host, however it is written.
        Case(text: "https://yourbank.com", href: "https://yourbank.com/login", differs: false),
        Case(text: "YourBank.COM", href: "https://yourbank.com/", differs: false),
        Case(text: "yourbank.com.", href: "https://yourbank.com/", differs: false),
        Case(text: "https://yourbank.com", href: "https://yourbank.com./", differs: false),
        Case(text: "www.yourbank.com", href: "https://yourbank.com/", differs: false),
        Case(text: "bücher.de", href: "https://xn--bcher-kva.de/", differs: false),
        Case(text: "https://xn--bcher-kva.de", href: "https://bücher.de/", differs: false),
        Case(text: "ＹＯＵＲＢＡＮＫ.com", href: "https://yourbank.com/", differs: false),
        Case(text: "yourbank.com", href: "https://%79ourbank.com/", differs: false),
        Case(text: "例え.テスト", href: "https://xn--r8jz45g.xn--zckzah/", differs: false),
        // Look-alikes: a Cyrillic а in a Latin name, written as Unicode or as Punycode, on either side.
        Case(text: "paypal.com", href: "https://pаypal.com/", differs: true),
        Case(text: "paypal.com", href: "https://xn--pypal-4ve.com/", differs: true),
        Case(text: "pаypal.com", href: "https://xn--pypal-4ve.com/", differs: true),
        Case(text: "аpple.com", href: "https://аpple.com/", differs: true),
        // A right-to-left override or an invisible character in the host.
        Case(text: "moc.knabruoy\u{202E}", href: "https://moc.knabruoy\u{202E}/", differs: true),
        Case(text: "yourbank.com", href: "https://your\u{200B}bank.com/", differs: true),
        Case(text: "your\u{202E}bank.com", href: "https://yourbank.com/", differs: true),
        // An address that misleads whatever the text says: a name before an `@`, a slash look-alike in the host.
        Case(text: "Click here", href: "https://yourbank.com@evil.example/", differs: true),
        Case(text: "https://yourbank.com@evil.example/", href: "https://yourbank.com@evil.example/", differs: true),
        Case(text: "Click here", href: "https://yourbank.com\u{2215}login.evil.example/", differs: true),
        Case(text: "Click here", href: "https://pаypal.com/", differs: true),
        Case(text: "Click here", href: "https://bücher.de/", differs: false),
        // Text that is not an address.
        Case(text: "Click here", href: "https://evil.example/", differs: false),
        Case(text: "e.g", href: "https://evil.example/", differs: false),
        Case(text: "v1.2", href: "https://evil.example/", differs: false),
        Case(text: "alice@yourbank.com", href: "https://evil.example/", differs: false),
        Case(text: "see yourbank.com", href: "https://evil.example/", differs: false),
        Case(text: "WWW.News-24.Example/press", href: "https://news-24.example/", differs: false),
        Case(text: "news-24.example:80/archive", href: "https://other.example/", differs: true),
        Case(text: "news-24.example?section=2", href: "https://other.example/", differs: true),
        Case(text: "news..example", href: "https://other.example/", differs: false),
        Case(text: "news_24.example", href: "https://other.example/", differs: false),
        Case(text: "news.v1", href: "https://other.example/", differs: false),
        Case(text: "news.example", href: "https://example.org/@person", differs: true),
        Case(text: "Example", href: "https://example.org/@person", differs: false),
    ]

    /// Bare ASCII labels and the same names with a trailing dot have identical display and comparison forms.
    @Test(arguments: ["WWW.News-24.Example", "foo.local", "ROOM_5", "42.sub.domain", "127.0.0.1", "www.xn--bcher-kva.de"])
    func simpleNamesAgreeWithTheFullNormalization(_ name: String) throws {
        // Arrange
        let qualified = try #require(ComparableHost(name + "."))

        // Act
        let host = try #require(ComparableHost(name))

        // Assert
        #expect(host == qualified)
        #expect(host.display == qualified.display)
    }

    /// Each case of the table is marked, or not, as it says.
    @Test(arguments: cases)
    func disclosureFollowsTheTable(_ link: Case) throws {
        // Arrange
        let url = try LinkURL(link.href)

        // Act
        let disclosure = LinkDisclosure.of(url: url, visibleText: link.text)

        // Assert
        #expect(disclosure.differs == link.differs)
    }

    /// The question names the hosts so they cannot deceive: a look-alike by its Punycode, a clean Unicode host with its
    /// Punycode after it, and an override never reaches the words.
    @Test func theQuestionNamesTheHostsInASafeForm() throws {
        // Arrange
        let lookAlike = try LinkURL("https://pаypal.com/")
        let reordered = try LinkURL("https://yourbank.com/")
        let unicode = try LinkURL("https://bücher.de/")

        // Act
        let first = LinkDisclosure.of(url: lookAlike, visibleText: "paypal.com")
        let second = LinkDisclosure.of(url: reordered, visibleText: "your\u{202E}bank.com")
        let third = LinkDisclosure.of(url: unicode, visibleText: "yourbank.com")

        // Assert
        #expect(first == .destinationDiffers(shown: "paypal.com", real: "xn--pypal-4ve.com"))
        guard case .destinationDiffers(let shown, let real) = second else {
            Issue.record("the override was not marked")
            return
        }
        #expect(!shown.unicodeScalars.contains("\u{202E}"))
        #expect(real == "yourbank.com")
        #expect(third == .destinationDiffers(shown: "yourbank.com", real: "bücher.de (xn--bcher-kva.de)"))
    }

    /// An address that begins with a name before an `@` names that name, and the host it really goes to.
    @Test func aNameBeforeTheAtIsNamedAsWhatTheAddressReads() throws {
        // Arrange
        let url = try LinkURL("https://yourbank.com:secret@evil.example/login")

        // Act
        let disclosure = LinkDisclosure.of(url: url, visibleText: "https://yourbank.com:secret@evil.example/login")

        // Assert
        #expect(disclosure == .misleadingAddress(real: "evil.example", reads: "yourbank.com"))
    }

    /// Punycode round-trips RFC 3492's own examples, and text that is not Punycode is refused rather than misread.
    @Test func punycodeFollowsRFC3492() {
        // Arrange
        let samples: [(String, String)] = [
            ("bücher", "bcher-kva"), ("例え", "r8jz45g"), ("テスト", "zckzah"), ("pаypal", "pypal-4ve"),
            ("他们为什么不说中文", "ihqwcrb4cv8a8dqg056pqjye"),
        ]

        // Act
        let encoded = samples.map { Punycode.encode(Array($0.0.unicodeScalars)) }
        let decoded = samples.map { Punycode.decode($0.1).map { String(String.UnicodeScalarView($0)) } }

        // Assert
        #expect(encoded == samples.map(\.1))
        #expect(decoded == samples.map(\.0))
        #expect(Punycode.decode("bcher-kv!") == nil)
        #expect(Punycode.decode("99999999999999999999") == nil)
    }

    /// The tooltip and question's address shows a reordering or invisible character percent-encoded, as the browser
    /// sends it; any other address as written.
    @Test func theShownAddressEncodesHiddenFormatting() throws {
        // Arrange
        let reordered = try LinkURL("https://moc.knab\u{202E}.example/")
        let plain = try LinkURL("https://bücher.de/a?b=c")

        // Act
        let shownReordered = reordered.shownAddress
        let shownPlain = plain.shownAddress

        // Assert
        #expect(shownReordered == "https://moc.knab%E2%80%AE.example/")
        #expect(shownPlain == "https://bücher.de/a?b=c")
    }
}
