/// The forms a base string takes by count, so a count of one never reads "1 conversations" (ES 1.8.13).
///
/// The forms come from `Localization/en.stringsdict`, Apple's plural format beside the base strings, and the
/// generator checks them: one integer argument chooses the form, `other` is the key's base template itself, and the
/// other forms use the same arguments, the choosing count optionally left out. The base language is English, whose
/// plural rule (CLDR) has two categories: `one` for a count of exactly one, `other` for every other count. As in
/// Apple's format, an explicit `zero` form, when there is one, is used for a count of zero.
///
/// ```swift
/// let forms = L10nPluralForms(selector: .p2, zero: nil, one: oneTemplate)
/// let template = forms.template(for: 1) ?? key.base    // the `one` form
/// ```
package struct L10nPluralForms: Sendable, Equatable {
    /// The position of the integer argument whose value chooses the form.
    package let selector: L10nPosition
    /// The form for a count of zero, when the string has one.
    package let zero: L10nTemplate?
    /// The form for a count of one, when the string has one.
    package let one: L10nTemplate?

    /// Forms chosen by the integer argument at `selector`; the base template is the `other` form.
    package init(selector: L10nPosition, zero: L10nTemplate?, one: L10nTemplate?) {
        self.selector = selector
        self.zero = zero
        self.one = one
    }

    /// The form for `count`, or `nil` when the count takes the `other` form, which is the key's base template.
    package func template(for count: Int) -> L10nTemplate? {
        switch count.magnitude {
        case 0: zero
        case 1: one
        default: nil
        }
    }

    /// The form for the count among `arguments`, or `nil` when the `other` form applies or the selector's argument is
    /// not an integer, which the generated `L10n` functions never pass.
    package func template(for arguments: [L10nArgument]) -> L10nTemplate? {
        guard case .integer(let count)? = arguments.dropFirst(selector.index).first else { return nil }
        return template(for: count)
    }
}
