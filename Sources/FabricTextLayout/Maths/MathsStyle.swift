/// TeX's eight maths styles (TeXbook chapter 17): display, text, script and script-script, each normal or cramped.
///
/// The style decides the size atoms are set at, how far scripts move, which fraction parameters apply and whether
/// the medium and thick spaces between atoms appear. Sub-formulas derive their style from their parent's by the
/// rules of Appendix G, so the whole formula's sizes follow from the style it starts in: display for a block, text
/// for an inline formula.
struct MathsStyle: Hashable, Sendable {
    /// Display, text, script or script-script.
    let level: MathsStyleLevel
    /// Whether superscripts are lowered (inside denominators, radicands and subscripts).
    let cramping: MathsCramping

    /// Display style, the style of a block formula.
    static let display = MathsStyle(level: .display, cramping: .normal)
    /// Text style, the style of an inline formula.
    static let text = MathsStyle(level: .text, cramping: .normal)

    /// The size of this style relative to the formula's base size: TeX's 10, 7 and 5 points at 10 points.
    var scale: Double {
        switch level {
        case .display, .text: 1
        case .script: 0.7
        case .scriptScript: 0.5
        }
    }

    /// Whether this is a script style, where the medium and thick spaces between atoms are dropped.
    var isScript: Bool {
        switch level {
        case .display, .text: false
        case .script, .scriptScript: true
        }
    }

    /// The style of a superscript (TeX's rule: D and T go to S, S and SS to SS, cramping kept).
    var superscriptStyle: MathsStyle {
        MathsStyle(level: level.scriptLevel, cramping: cramping)
    }

    /// The style of a subscript: the superscript style, cramped.
    var subscriptStyle: MathsStyle {
        MathsStyle(level: level.scriptLevel, cramping: .cramped)
    }

    /// The style of a fraction's numerator: D goes to T, T to S, S and SS to SS, cramping kept.
    var numerator: MathsStyle {
        MathsStyle(level: level.fractionLevel, cramping: cramping)
    }

    /// The style of a fraction's denominator: the numerator style, cramped.
    var denominator: MathsStyle {
        MathsStyle(level: level.fractionLevel, cramping: .cramped)
    }

    /// The same level, cramped (radicands, accented bases, overlined lists).
    var cramped: MathsStyle {
        MathsStyle(level: level, cramping: .cramped)
    }

    /// This style switched to `level` by `\displaystyle` and its relatives; cramping is kept, as in TeX.
    func switched(to level: MathsStyleSwitch) -> MathsStyle {
        let next: MathsStyleLevel =
            switch level {
            case .display: .display
            case .text: .text
            case .script: .script
            case .scriptScript: .scriptScript
            }
        return MathsStyle(level: next, cramping: cramping)
    }
}

/// The four style sizes.
enum MathsStyleLevel: Hashable, Sendable {
    /// Display style.
    case display
    /// Text style.
    case text
    /// Script style.
    case script
    /// Script-script style.
    case scriptScript

    /// The level of a script set in this level.
    var scriptLevel: MathsStyleLevel {
        switch self {
        case .display, .text: .script
        case .script, .scriptScript: .scriptScript
        }
    }

    /// The level of a fraction's parts set in this level.
    var fractionLevel: MathsStyleLevel {
        switch self {
        case .display: .text
        case .text: .script
        case .script, .scriptScript: .scriptScript
        }
    }
}

/// Whether a style is cramped.
enum MathsCramping: Hashable, Sendable {
    /// Superscripts rise by `sup1` or `sup2`.
    case normal
    /// Superscripts rise only by `sup3`.
    case cramped
}

/// The space TeX puts between two adjacent atoms (TeXbook chapter 18, the table on page 170).
enum MathsSpacing: Sendable {
    /// The space between an atom of class `left` and one of class `right` in `style`, in maths units.
    static func mu(between left: MathsAtomKind, and right: MathsAtomKind, in style: MathsStyle) -> Double {
        switch table(left, right) {
        case .none: 0
        case .thin: 3
        case .thinOutsideScripts: style.isScript ? 0 : 3
        case .medium: style.isScript ? 0 : 4
        case .thick: style.isScript ? 0 : 5
        }
    }

    /// The table entry for a pair of classes. Pairs TeX's binary rule makes impossible (a binary operation next to a
    /// relation, say) are none.
    private static func table(_ left: MathsAtomKind, _ right: MathsAtomKind) -> MathsGap {
        switch (left, right) {
        case (.ordinary, .largeOperator): .thin
        case (.ordinary, .binary): .medium
        case (.ordinary, .relation): .thick
        case (.ordinary, .inner): .thinOutsideScripts
        case (.largeOperator, .ordinary), (.largeOperator, .largeOperator): .thin
        case (.largeOperator, .relation): .thick
        case (.largeOperator, .inner): .thinOutsideScripts
        case (.binary, .ordinary), (.binary, .largeOperator), (.binary, .opening), (.binary, .inner): .medium
        case (.relation, .ordinary), (.relation, .largeOperator), (.relation, .opening), (.relation, .inner): .thick
        case (.closing, .largeOperator): .thin
        case (.closing, .binary): .medium
        case (.closing, .relation): .thick
        case (.closing, .inner): .thinOutsideScripts
        case (.punctuation, .ordinary), (.punctuation, .largeOperator), (.punctuation, .relation),
            (.punctuation, .opening), (.punctuation, .closing), (.punctuation, .punctuation), (.punctuation, .inner):
            .thinOutsideScripts
        case (.inner, .ordinary), (.inner, .opening), (.inner, .punctuation), (.inner, .inner): .thinOutsideScripts
        case (.inner, .largeOperator): .thin
        case (.inner, .binary): .medium
        case (.inner, .relation): .thick
        default: .none
        }
    }
}

/// An entry of TeX's spacing table.
private enum MathsGap: Sendable {
    /// No space.
    case none
    /// A thin space (3 mu) in every style.
    case thin
    /// A thin space outside script styles.
    case thinOutsideScripts
    /// A medium space (4 mu) outside script styles.
    case medium
    /// A thick space (5 mu) outside script styles.
    case thick
}
