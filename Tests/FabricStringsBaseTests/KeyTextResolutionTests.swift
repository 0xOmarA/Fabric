import FabricCore
import Testing

import FabricStringsBase

/// A key list as the generator writes one for the window.
private enum WindowKey: String, CaseIterable, L10nKeyed {
    /// A count of messages, with forms for zero and one.
    case messageCount
    /// A greeting naming a person.
    case greeting

    /// The English templates.
    var base: L10nTemplate {
        switch self {
        case .messageCount:
            L10nTemplate(segments: [.placeholder(L10nPlaceholder(position: .p1, kind: .integer)), .literal(" messages")])
        case .greeting:
            L10nTemplate(segments: [.literal("Hello "), .placeholder(L10nPlaceholder(position: .p1, kind: .text))])
        }
    }

    /// The forms by count.
    var pluralForms: L10nPluralForms? {
        switch self {
        case .messageCount:
            L10nPluralForms(
                selector: .p1, zero: L10nTemplate(segments: [.literal("No messages")]),
                one: L10nTemplate(segments: [.literal("One message")]))
        case .greeting:
            nil
        }
    }
}

/// A module's own list holding one of the window's keys, as the generator writes one for FabricNotify.
private enum ModuleKey: String, CaseIterable, L10nKeyed {
    /// The window's greeting.
    case greeting

    /// The same English template as the window's.
    var base: L10nTemplate { WindowKey.greeting.base }

    /// No forms.
    var pluralForms: L10nPluralForms? { nil }
}

/// A key whose text is the window's but whose template counts instead of naming, so a translation that fits one does
/// not fit the other.
private enum CountingKey: String, CaseIterable, L10nKeyed {
    /// A greeting with a count in place of the name.
    case greeting

    /// A template with an integer where the window's has text.
    var base: L10nTemplate {
        L10nTemplate(segments: [.literal("Hello "), .placeholder(L10nPlaceholder(position: .p1, kind: .integer))])
    }

    /// No forms.
    var pluralForms: L10nPluralForms? { nil }
}

/// The resolver finds a key's translation by its text, so every generated key list resolves through the same tables,
/// and judges a translation against the base of the key that asks (ES 1.8.13, C104).
struct KeyTextResolutionTests {
    /// A key of a module's own list and the same key of the window's list render the same translation.
    @Test func everyListOfAKeyResolvesItsTranslation() {
        // Arrange
        let resolver = L10nResolver(translations: ["greeting": "Bonjour %1$@"])
        let ada: [L10nArgument] = [.user(UserText("Ada"))]

        // Act
        let window = resolver.render(key: WindowKey.greeting, arguments: ada)
        let module = resolver.render(key: ModuleKey.greeting, arguments: ada)

        // Assert
        #expect(window == "Bonjour \u{2068}Ada\u{2069}")
        #expect(module == window)
        #expect(resolver.rejection(of: WindowKey.greeting) == nil)
    }

    /// A translation whose placeholders fit one key's base and not another's is used for the first and refused for
    /// the second, which renders its own base.
    @Test func placeholdersAreJudgedAgainstTheAskingKeysBase() {
        // Arrange
        let resolver = L10nResolver(translations: ["greeting": "Bonjour %1$@"])

        // Act
        let counting = resolver.render(key: CountingKey.greeting, arguments: [.integer(3)])

        // Assert
        #expect(counting == "Hello 3")
        #expect(resolver.rejection(of: CountingKey.greeting) == .placeholdersDiffer)
        #expect(resolver.template(forKey: CountingKey.greeting) == CountingKey.greeting.base)
    }

    /// A translation that does not parse or shows nothing is refused for every key, with its reason, and the key renders
    /// from its base; a key without a translation has no rejection.
    @Test func unusableTranslationsAreRefusedWithTheirReason() {
        // Arrange
        let unparsable = L10nResolver(translations: ["greeting": "Bonjour %s"])
        let blank = L10nResolver(translations: ["greeting": "  "])
        let none = L10nResolver(translations: ["other": "Autre"])
        let ada: [L10nArgument] = [.user(UserText("Ada"))]

        // Act
        let rendered = [unparsable, blank, none].map { $0.render(key: ModuleKey.greeting, arguments: ada) }

        // Assert
        #expect(rendered == Array(repeating: "Hello \u{2068}Ada\u{2069}", count: 3))
        #expect(unparsable.rejection(of: ModuleKey.greeting) == .unparsable(.unsupportedSpecifier("s")))
        #expect(blank.rejection(of: ModuleKey.greeting) == .blank)
        #expect(none.rejection(of: ModuleKey.greeting) == nil)
    }

    /// Without a translation a counted key takes its base form for the count; a translation, when used, replaces every
    /// form.
    @Test func pluralFormsComeFromTheKeyUnlessTranslated() {
        // Arrange
        let base = L10nResolver(translations: [:])
        let translated = L10nResolver(translations: ["messageCount": "%1$d Nachrichten"])

        // Act
        let counts = [0, 1, 2].map { base.render(key: WindowKey.messageCount, arguments: [.integer($0)]) }
        let translatedOne = translated.render(key: WindowKey.messageCount, arguments: [.integer(1)])

        // Assert
        #expect(counts == ["No messages", "One message", "2 messages"])
        #expect(translatedOne == "1 Nachrichten")
    }
}
