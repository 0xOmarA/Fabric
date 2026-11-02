/// A parsed formula: TeX's maths list, the input of the typesetter (TeXbook chapter 17, Appendix G).
///
/// `MathsParser` makes it from a `data-mx-maths` source and `MathsTypesetter` turns it into boxes. Every construct
/// the parser accepts has a case here and every case is typeset, so a formula is either parsed completely or not at
/// all: there is no "unknown" node a layout could skip, which is how a formula is never typeset in part.
struct MathsList: Hashable, Sendable {
    /// The list's items in reading order.
    let nodes: [MathsNode]

    /// A list of `nodes`.
    init(_ nodes: [MathsNode]) {
        self.nodes = nodes
    }

    /// The empty list, the nucleus of a script attached to nothing (`^2` at the start of a formula).
    static let empty = MathsList([])
}

/// One item of a maths list.
enum MathsNode: Hashable, Sendable {
    /// An atom: a nucleus with its kind and scripts.
    case atom(MathsAtom)
    /// Explicit horizontal space (`\,`, `\quad`, `~`), never removed or stretched.
    case space(MathsSpace)
    /// A style switch (`\displaystyle`) that holds for the rest of the enclosing list.
    case style(MathsStyleSwitch)
}

/// An atom: what TeX calls a noad. Its kind decides the space around it, its nucleus what is drawn.
struct MathsAtom: Hashable, Sendable {
    /// The class that decides the inter-atom spacing.
    let kind: MathsAtomKind
    /// What the atom shows.
    let nucleus: MathsNucleus
    /// Its superscript and subscript.
    var scripts: MathsScripts
    /// Where a large operator's scripts go.
    var limits: MathsLimits

    /// An atom of `kind` showing `nucleus`, with no scripts and the operator's default limits.
    init(kind: MathsAtomKind, nucleus: MathsNucleus, scripts: MathsScripts = .none, limits: MathsLimits = .automatic) {
        self.kind = kind
        self.nucleus = nucleus
        self.scripts = scripts
        self.limits = limits
    }
}

/// TeX's atom classes (TeXbook chapter 17): the spacing table of chapter 18 is indexed by them.
enum MathsAtomKind: Hashable, Sendable, CaseIterable {
    /// An ordinary symbol: a variable, a digit, a group.
    case ordinary
    /// A large operator: `\sum`, `\int`, `\lim`, `\sin`.
    case largeOperator
    /// A binary operation: `+`, `\times`.
    case binary
    /// A relation: `=`, `\le`, `\to`.
    case relation
    /// An opening delimiter: `(`, `[`.
    case opening
    /// A closing delimiter: `)`, `]`, `!`.
    case closing
    /// Punctuation: `,`, `;`.
    case punctuation
    /// An inner formula: a fraction or a `\left…\right` group.
    case inner
}

/// What an atom shows.
indirect enum MathsNucleus: Hashable, Sendable {
    /// One symbol or a run of text in one font, already mapped to the code points it shows.
    case symbol(MathsGlyphText)
    /// A braced group, typeset as a box of its own.
    case group(MathsList)
    /// `\frac`, `\dfrac`, `\tfrac` or `\binom`.
    case fraction(MathsFraction)
    /// `\sqrt` with or without an index.
    case radical(MathsRadical)
    /// `\left`, `\middle`, `\right` around a list: the delimiters grow with it.
    case delimited(MathsDelimited)
    /// A delimiter of a fixed size (`\big(`, `\Bigg\}`).
    case sizedDelimiter(MathsDelimiter, MathsDelimiterStep)
    /// An accent over its base (`\hat`, `\vec`, `\widetilde`).
    case accent(MathsAccent, MathsList)
    /// A rule over (`\overline`) or under (`\underline`) a list.
    case line(MathsLinePlacement, MathsList)
    /// A large operator symbol (`\sum`), drawn larger in display style.
    case largeSymbol(MathsGlyphText)
    /// A named operator (`\sin`, `\operatorname{rank}`), set upright.
    case operatorName(String)
    /// A matrix, `cases`, `aligned` or `array` environment.
    case array(MathsArray)
}

/// Text in one maths font: the code points to draw and the face of the body font they are drawn in.
///
/// Maths letters are mapped to their Unicode maths alphanumeric code points by the parser (`MathsAlphabet`), so an
/// italic `x` is U+1D465 drawn in the regular face and Core Text's cascade picks a font that has it; `\text` keeps
/// ordinary code points and may ask for the bold or italic face.
struct MathsGlyphText: Hashable, Sendable {
    /// The code points.
    let text: String
    /// Regular or bold.
    let weight: FontWeight
    /// Upright or italic.
    let slant: FontSlant

    /// `text` in the regular upright face.
    init(_ text: String, weight: FontWeight = .regular, slant: FontSlant = .upright) {
        self.text = text
        self.weight = weight
        self.slant = slant
    }
}

/// An atom's scripts. Each combination is its own case, so a second superscript (`x^1^2`, which TeX refuses) has no
/// representation.
enum MathsScripts: Hashable, Sendable {
    /// No scripts.
    case none
    /// A superscript only.
    case superscript(MathsList)
    /// A subscript only.
    case `subscript`(MathsList)
    /// Both.
    case both(superscript: MathsList, subscript: MathsList)
}

/// Where a large operator puts its scripts.
enum MathsLimits: Hashable, Sendable {
    /// Above and below in display style for operators that take limits (`\sum`, `\lim`), beside otherwise.
    case automatic
    /// Above and below in every style (`\limits`).
    case above
    /// Beside in every style (`\nolimits`).
    case beside
}

/// `\frac` and its relatives.
struct MathsFraction: Hashable, Sendable {
    /// The part above the bar.
    let numerator: MathsList
    /// The part below the bar.
    let denominator: MathsList
    /// Whether a bar is drawn (`\binom` has none).
    let bar: MathsFractionBar
    /// The style the fraction is set in: the surrounding one, or forced by `\dfrac` and `\tfrac`.
    let style: MathsFractionStyle
    /// The delimiters around it (parentheses for `\binom`).
    let delimiters: MathsFractionDelimiters
}

/// Whether a fraction draws its bar.
enum MathsFractionBar: Hashable, Sendable {
    /// A bar of the default rule thickness.
    case rule
    /// No bar, as in a binomial coefficient.
    case none
}

/// The style a fraction is set in.
enum MathsFractionStyle: Hashable, Sendable {
    /// The surrounding style (`\frac`).
    case inherited
    /// Display style (`\dfrac`).
    case display
    /// Text style (`\tfrac`).
    case text
}

/// The delimiters TeX puts around a generalised fraction.
enum MathsFractionDelimiters: Hashable, Sendable {
    /// None.
    case none
    /// Parentheses (`\binom`).
    case parentheses
}

/// `\sqrt[index]{radicand}`.
struct MathsRadical: Hashable, Sendable {
    /// The root's index, or none for a square root.
    let index: MathsRadicalIndex
    /// What is under the sign.
    let radicand: MathsList
}

/// A radical's index.
enum MathsRadicalIndex: Hashable, Sendable {
    /// A square root.
    case none
    /// `\sqrt[n]`: the index set small in the sign's notch.
    case present(MathsList)
}

/// A `\left…\right` group: the body split at its `\middle` delimiters.
struct MathsDelimited: Hashable, Sendable {
    /// The opening delimiter.
    let left: MathsDelimiter
    /// The body's parts, one more than there are middle delimiters.
    let parts: [MathsList]
    /// The `\middle` delimiters between the parts.
    let middles: [MathsDelimiter]
    /// The closing delimiter.
    let right: MathsDelimiter
}

/// A delimiter that can grow.
enum MathsDelimiter: Hashable, Sendable, CaseIterable {
    /// `.`: an empty delimiter that only takes space.
    case null
    /// `(`
    case leftParenthesis
    /// `)`
    case rightParenthesis
    /// `[`
    case leftBracket
    /// `]`
    case rightBracket
    /// `\{`
    case leftBrace
    /// `\}`
    case rightBrace
    /// `\langle`
    case leftAngle
    /// `\rangle`
    case rightAngle
    /// `|`
    case bar
    /// `\|`
    case doubleBar
    /// `\lfloor`
    case leftFloor
    /// `\rfloor`
    case rightFloor
    /// `\lceil`
    case leftCeiling
    /// `\rceil`
    case rightCeiling
    /// `/`
    case slash
    /// `\backslash`
    case backslash
    /// `\uparrow`
    case upArrow
    /// `\downarrow`
    case downArrow
    /// `\updownarrow`
    case upDownArrow
    /// `\Uparrow`
    case doubleUpArrow
    /// `\Downarrow`
    case doubleDownArrow
    /// `\Updownarrow`
    case doubleUpDownArrow

    /// The code point drawn for the delimiter; empty for the null delimiter.
    var glyph: String {
        switch self {
        case .null: ""
        case .leftParenthesis: "("
        case .rightParenthesis: ")"
        case .leftBracket: "["
        case .rightBracket: "]"
        case .leftBrace: "{"
        case .rightBrace: "}"
        case .leftAngle: "\u{27E8}"
        case .rightAngle: "\u{27E9}"
        case .bar: "|"
        case .doubleBar: "\u{2016}"
        case .leftFloor: "\u{230A}"
        case .rightFloor: "\u{230B}"
        case .leftCeiling: "\u{2308}"
        case .rightCeiling: "\u{2309}"
        case .slash: "/"
        case .backslash: "\\"
        case .upArrow: "\u{2191}"
        case .downArrow: "\u{2193}"
        case .upDownArrow: "\u{2195}"
        case .doubleUpArrow: "\u{21D1}"
        case .doubleDownArrow: "\u{21D3}"
        case .doubleUpDownArrow: "\u{21D5}"
        }
    }
}

/// The four fixed delimiter heights, as plain TeX defines them: 8.5, 11.5, 14.5 and 17.5 points at 10 points.
enum MathsDelimiterStep: Hashable, Sendable, CaseIterable {
    /// `\big`
    case big
    /// `\Big`
    case bigger
    /// `\bigg`
    case biggest
    /// `\Bigg`
    case huge

    /// The height in ems.
    var ems: Double {
        switch self {
        case .big: 0.85
        case .bigger: 1.15
        case .biggest: 1.45
        case .huge: 1.75
        }
    }
}

/// An accent and how it is drawn.
enum MathsAccent: Hashable, Sendable, CaseIterable {
    /// `\hat`
    case hat
    /// `\widehat`, stretched to its base.
    case wideHat
    /// `\check`
    case check
    /// `\tilde`
    case tilde
    /// `\widetilde`, stretched to its base.
    case wideTilde
    /// `\acute`
    case acute
    /// `\grave`
    case grave
    /// `\dot`
    case dot
    /// `\ddot`
    case doubleDot
    /// `\breve`
    case breve
    /// `\bar`
    case bar
    /// `\vec`
    case vector
    /// `\mathring`
    case ring

    /// The spacing form of the accent's character.
    var glyph: String {
        switch self {
        case .hat, .wideHat: "\u{02C6}"
        case .check: "\u{02C7}"
        case .tilde, .wideTilde: "\u{02DC}"
        case .acute: "\u{00B4}"
        case .grave: "\u{02CB}"
        case .dot: "\u{02D9}"
        case .doubleDot: "\u{00A8}"
        case .breve: "\u{02D8}"
        case .bar: "\u{00AF}"
        case .vector: "\u{2192}"
        case .ring: "\u{02DA}"
        }
    }

    /// Whether the accent stretches to the width of its base.
    var stretches: Bool {
        switch self {
        case .wideHat, .wideTilde: true
        case .hat, .check, .tilde, .acute, .grave, .dot, .doubleDot, .breve, .bar, .vector, .ring: false
        }
    }
}

/// Whether a line goes over or under its list.
enum MathsLinePlacement: Hashable, Sendable {
    /// `\overline`
    case over
    /// `\underline`
    case under
}

/// A matrix-like environment: rows of cells, aligned in columns.
struct MathsArray: Hashable, Sendable {
    /// The rows, each a list of cells.
    let rows: [[MathsList]]
    /// How each column aligns its cells; columns past the end align like the last.
    let alignments: [MathsColumnAlignment]
    /// The style the cells are set in.
    let cellStyle: MathsArrayCellStyle
    /// The space between columns.
    let spacing: MathsColumnSpacing
    /// The delimiters around the array.
    let left: MathsDelimiter
    /// The closing delimiter.
    let right: MathsDelimiter
}

/// How a column aligns its cells.
enum MathsColumnAlignment: Hashable, Sendable {
    /// Flush left.
    case left
    /// Centred.
    case center
    /// Flush right.
    case right
}

/// The space between an array's columns.
enum MathsColumnSpacing: Hashable, Sendable {
    /// The same gap, in ems, between every two columns (`matrix`, `cases`, `array`).
    case uniform(Double)
    /// `aligned`: no gap inside each right-and-left pair of columns, `gap` ems between pairs.
    case pairs(gap: Double)
}

/// The style of an array's cells.
enum MathsArrayCellStyle: Hashable, Sendable {
    /// Text style, as `matrix` and `cases` use.
    case text
    /// Display style, as `aligned` uses.
    case display
}

/// Explicit space, in maths units (eighteenths of the current quad) or in ems.
struct MathsSpace: Hashable, Sendable {
    /// The amount.
    let amount: MathsSpaceAmount
}

/// How explicit space is measured.
enum MathsSpaceAmount: Hashable, Sendable {
    /// Maths units: `\,` is 3, `\:` 4, `\;` 5, `\!` −3; they shrink with the style.
    case mu(Double)
    /// Ems of the current size: `\quad` is 1.
    case em(Double)
}

/// `\displaystyle`, `\textstyle`, `\scriptstyle` and `\scriptscriptstyle`.
enum MathsStyleSwitch: Hashable, Sendable {
    /// Display style.
    case display
    /// Text style.
    case text
    /// Script style.
    case script
    /// Script-script style.
    case scriptScript
}
