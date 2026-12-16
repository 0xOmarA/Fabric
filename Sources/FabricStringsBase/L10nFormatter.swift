package import FabricCore

/// The single-pass positional formatter of localised strings (ES 1.8.13, C98).
///
/// It walks the segments of a template once. Literal text is copied and each placeholder is replaced by its
/// argument, which is appended to the output and never scanned again, so an argument that looks like a
/// placeholder, a Markdown shortcut or an interpolation (`%1$@`, `%@`, `%%`, `\(x)`, `$5 and $10`) comes out
/// exactly as it went in. It cannot throw and has no failure path that drops the whole string: a placeholder
/// whose argument is missing or of the wrong kind renders as nothing, a case that the generated `L10n`
/// functions and the validated translations of `L10nResolver` cannot reach (C104).
///
/// ```swift
/// let template = L10nFormat.inviteBody.base
/// let text = L10nFormatter.format(template, arguments: [.user(UserText("Ada"))])
/// ```
package enum L10nFormatter {
    /// The template with each placeholder replaced by the argument at its position.
    ///
    /// Text arguments are wrapped in first-strong isolates (U+2068 and U+2069) so a name in the opposite
    /// direction cannot reorder the template around it. Integers are written as ASCII digits, never through a
    /// locale-aware formatter, unless the caller supplies the presentation of a displayed count.
    package static func format(_ template: L10nTemplate, arguments: [L10nArgument], integerText: (Int) -> String = { String($0) }) -> String {
        template.segments.reduce(into: "") { output, segment in
            switch segment {
            case .literal(let text):
                output += text
            case .placeholder(let placeholder):
                output += rendering(placeholder, arguments: arguments, integerText: integerText)
            }
        }
    }

    /// The text for one placeholder, empty when there is no argument of the right kind at its position.
    private static func rendering(_ placeholder: L10nPlaceholder, arguments: [L10nArgument], integerText: (Int) -> String) -> String {
        guard let argument = arguments.dropFirst(placeholder.position.index).first else { return "" }
        return argument.rendering(as: placeholder.kind, integerText: integerText) ?? ""
    }
}

/// A value passed to a placeholder, typed so that user content can only arrive as `UserText`.
package enum L10nArgument: Sendable, Equatable {
    /// User-authored text such as a display name, a room name or a message preview.
    case user(UserText)
    /// Other text that is not user-authored, such as a sanitised file name or a Matrix identifier.
    case plain(String)
    /// An integer such as a message count.
    case integer(Int)

    /// What this argument inserts into a slot of `kind`, or `nil` when the argument cannot fill it.
    fileprivate func rendering(as kind: L10nPlaceholderKind, integerText: (Int) -> String) -> String? {
        switch (self, kind) {
        case (.user(let text), .text): BidiIsolation.isolate(text.revealForDisplay())
        case (.plain(let text), .text): BidiIsolation.isolate(text)
        case (.integer(let value), .integer): integerText(value)
        case (.user, .integer), (.plain, .integer), (.integer, .text): nil
        }
    }
}
