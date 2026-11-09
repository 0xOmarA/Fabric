internal import Foundation

/// The locale a host runs in (`--locale`; BB-A18, C105): its identifier (`tr_TR`, `ar_EG`, `en_US_POSIX`) becomes the
/// process's region and its first preferred language, as a Mac set to that language and region starts an app.
///
/// macOS ignores `LANG` and `LC_ALL` for this: Foundation's current locale and the languages `URLSession` asks for come
/// from the `AppleLocale` and `AppleLanguages` preferences, read once, the first time the process asks. `apply()` puts
/// both in the argument domain, the domain an app's `-AppleLocale` launch arguments fill, before any other part of the
/// host has started, so everything the host does afterwards runs in that locale. `effect()` is what the process then
/// uses, which the `status` line reports so a test can tell that the locale took.
///
/// ```swift
/// try HostLocale(parsing: "tr_TR").apply()   // 1234.5 now formats as "1.234,5"
/// ```
struct HostLocale: Sendable, Equatable {
    /// The locale's identifier.
    let identifier: String

    /// The locale named by `text`: a language code, then optionally a region and variant, each joined by `_` (`ar`,
    /// `tr_TR`, `en_US_POSIX`); anything else is refused, so the value never reaches the preferences malformed.
    init(parsing text: String) throws(HostOptionError) {
        let parts = text.split(separator: "_", omittingEmptySubsequences: false)
        let wellFormed =
            !parts.isEmpty && parts.allSatisfy { part in !part.isEmpty && part.utf8.allSatisfy { Self.isLetter($0) } }
            && parts[0].utf8.allSatisfy { $0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "z") }
        guard wellFormed else {
            throw .malformed("--locale", text)
        }
        identifier = text
    }

    /// The language the process prefers first: the identifier's language and region as a language tag (`tr-TR`, and
    /// `en-US` for `en_US_POSIX`, which no language tag names).
    var language: String {
        identifier.split(separator: "_").prefix(2).joined(separator: "-")
    }

    /// Makes this the process's locale and first language. Called before the host builds anything, so nothing has read
    /// either yet.
    func apply() {
        let defaults = UserDefaults.standard
        var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        domain["AppleLocale"] = identifier
        domain["AppleLanguages"] = [language]
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
    }

    /// What the process uses now: its preferred languages, and how Foundation writes a number with no locale named
    /// (1234.5 is `1,234.5` in `en_US`, `1.234,5` in `tr_TR` and `١٬٢٣٤٫٥` in `ar_EG`), which shows the locale
    /// Foundation's own formatting took, not only the preference.
    static func effect() -> HostLocaleEffect {
        HostLocaleEffect(languages: Locale.preferredLanguages, number: (1_234.5).formatted())
    }

    /// Whether `byte` is an ASCII letter.
    private static func isLetter(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
    }
}

/// The locale a host process runs in, as its own formatting shows it.
struct HostLocaleEffect: Sendable, Equatable {
    /// The preferred languages, first one first.
    let languages: [String]
    /// 1234.5 written by Foundation's default number style.
    let number: String
}
