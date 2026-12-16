/// A localised format string already split into literal text and positional placeholders (ES 1.8.13).
///
/// Splitting happens once, when a template is built, so formatting is a single walk over `segments` that
/// appends arguments and never looks at them again (C98). The base templates are built by the generated
/// `L10n.base` and `L10nFormat.base` from `Localization/en.strings`; a translation is parsed with `init(parsing:)`, which accepts
/// only the grammar the generator accepts: `%%`, `%N$@` for text and `%N$d` for an integer, with `N` from 1
/// to 99. Anything else in a translation, such as `%s`, `%@` without a position or a stray `%`, is an error
/// there instead of being passed to a C formatter, so the base string is used in its place.
package struct L10nTemplate: Sendable, Equatable {
    /// The pieces of the template in order.
    package let segments: [L10nSegment]

    /// The distinct placeholders the template uses, which a translation must share with its base.
    package var placeholders: Set<L10nPlaceholder> {
        Set(
            segments.compactMap { segment in
                switch segment {
                case .literal: nil
                case .placeholder(let placeholder): placeholder
                }
            })
    }

    /// Whether the template shows nothing: no placeholder and only whitespace in its literals.
    package var isBlank: Bool {
        segments.allSatisfy { segment in
            switch segment {
            case .literal(let text): text.allSatisfy(\.isWhitespace)
            case .placeholder: false
            }
        }
    }

    /// A template made of the given segments; the generated base templates use it.
    package init(segments: [L10nSegment]) {
        self.segments = segments
    }

    /// Fixed text from the catalog. The generator has already resolved escaped percent signs.
    package static func literal(_ text: String) -> Self {
        Self(segments: [.literal(text)])
    }

    /// Parses the text of a translation.
    ///
    /// - Throws: `L10nTemplateError` for any percent sign that does not begin `%%`, `%N$@` or `%N$d`.
    package init(parsing template: String) throws(L10nTemplateError) {
        var segments: [L10nSegment] = []
        var literal = String.UnicodeScalarView()
        var rest = template.unicodeScalars[...]
        while let scalar = rest.popFirst() {
            guard scalar == "%" else {
                literal.append(scalar)
                continue
            }
            guard let next = rest.first else { throw .danglingPercent }
            if next == "%" {
                rest.removeFirst()
                literal.append("%")
                continue
            }
            let placeholder = try Self.placeholder(after: &rest)
            if !literal.isEmpty {
                segments.append(.literal(String(literal)))
                literal.removeAll()
            }
            segments.append(.placeholder(placeholder))
        }
        if !literal.isEmpty {
            segments.append(.literal(String(literal)))
        }
        self.segments = segments
    }

    /// Reads `N$@` or `N$d` from the text after a percent sign and consumes it.
    private static func placeholder(
        after rest: inout Substring.UnicodeScalarView
    ) throws(L10nTemplateError) -> L10nPlaceholder {
        let offending = L10nTemplateError.unsupportedSpecifier(String(String.UnicodeScalarView(rest.prefix(6))))
        let digits = rest.prefix { ("0"..."9").contains($0) }
        guard (1...2).contains(digits.count), let first = digits.first, first != "0" else { throw offending }
        guard let position = L10nPosition(rawValue: digits.reduce(0) { $0 * 10 + Int($1.value - 48) }) else {
            throw offending
        }
        rest.removeFirst(digits.count)
        guard rest.popFirst() == "$", let specifier = rest.popFirst() else { throw offending }
        switch specifier {
        case "@": return L10nPlaceholder(position: position, kind: .text)
        case "d": return L10nPlaceholder(position: position, kind: .integer)
        default: throw offending
        }
    }
}

/// One piece of a template: text copied as is, or the slot of a positional argument.
package enum L10nSegment: Sendable, Equatable {
    /// Text to copy to the output, with `%%` already reduced to `%`.
    case literal(String)
    /// The slot of the argument at a position.
    case placeholder(L10nPlaceholder)
}

/// A positional slot in a template: which argument, and what kind of value it takes.
package struct L10nPlaceholder: Sendable, Hashable {
    /// The position of the argument, as in `%2$@`. A position beyond the arguments passed renders as
    /// nothing, which the generated functions and validated translations never produce.
    package let position: L10nPosition
    /// The kind of value the slot takes.
    package let kind: L10nPlaceholderKind

    /// A slot for the argument at `position` of the given kind.
    package init(position: L10nPosition, kind: L10nPlaceholderKind) {
        self.position = position
        self.kind = kind
    }
}

/// The two kinds of value a template slot takes, written `@` and `d` in a placeholder.
package enum L10nPlaceholderKind: Sendable, Hashable {
    /// Text, written `%N$@`; inserted bidirectionally isolated.
    case text
    /// An integer, written `%N$d`; inserted as ASCII digits whatever the user's locale.
    case integer
}

/// Why a translation could not be parsed as a template.
package enum L10nTemplateError: Error, Sendable, Equatable {
    /// The text ends with a lone percent sign.
    case danglingPercent
    /// A percent sign begins something other than `%%`, `%N$@` or `%N$d`; carries the next characters so
    /// the fault line can name the offender.
    case unsupportedSpecifier(String)
}
