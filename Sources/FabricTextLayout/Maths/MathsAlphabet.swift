/// The maths alphabets: which Unicode code point a letter or digit becomes in each of TeX's maths fonts.
///
/// Unicode's Mathematical Alphanumeric Symbols block (U+1D400 to U+1D7FF) holds one alphabet per style, with holes
/// where an older code point already had the letter (the italic `h` is U+210E PLANCK CONSTANT, the double-struck `R`
/// U+211D). Mapping letters to these code points is what makes an italic `x` a maths `x` in any font Core Text's
/// cascade picks, and what lets copying and accessibility keep the distinction.
enum MathsAlphabet: Hashable, Sendable {
    /// Maths italic, the default for letters (`x`, `\mathit`).
    case italic
    /// Upright roman (`\mathrm`, `\operatorname`).
    case roman
    /// Bold (`\mathbf`).
    case bold
    /// Bold italic (`\boldsymbol`, `\bm`).
    case boldItalic
    /// Sans-serif (`\mathsf`).
    case sansSerif
    /// Monospace (`\mathtt`).
    case monospace
    /// Double-struck (`\mathbb`).
    case doubleStruck
    /// Script (`\mathcal`, `\mathscr`).
    case script
    /// Fraktur (`\mathfrak`).
    case fraktur

    /// The code points of an ASCII letter or digit in this alphabet, or nil when `character` is neither.
    func map(_ character: Character) -> String? {
        guard let ascii = character.asciiValue else {
            return nil
        }
        switch ascii {
        case 0x41...0x5A: return letter(offset: UInt32(ascii - 0x41), upper: true, original: character)
        case 0x61...0x7A: return letter(offset: UInt32(ascii - 0x61), upper: false, original: character)
        case 0x30...0x39: return digit(offset: UInt32(ascii - 0x30), original: character)
        default: return nil
        }
    }

    /// A letter: the alphabet's capital or small letter at `offset`, or the older code point filling its hole.
    private func letter(offset: UInt32, upper: Bool, original: Character) -> String {
        let base: UInt32
        switch self {
        case .roman: return String(original)
        case .italic: base = 0x1D434
        case .bold: base = 0x1D400
        case .boldItalic: base = 0x1D468
        case .sansSerif: base = 0x1D5A0
        case .monospace: base = 0x1D670
        case .doubleStruck: base = 0x1D538
        case .script: base = 0x1D49C
        case .fraktur: base = 0x1D504
        }
        if let hole = holes[original] {
            return String(Character(hole))
        }
        let scalar = Unicode.Scalar(base + (upper ? 0 : 26) + offset) ?? "?"
        return String(Character(scalar))
    }

    /// A digit: bold, double-struck, sans-serif and monospace have their own digits; the others keep the ASCII ones.
    private func digit(offset: UInt32, original: Character) -> String {
        let base: UInt32
        switch self {
        case .bold: base = 0x1D7CE
        case .doubleStruck: base = 0x1D7D8
        case .sansSerif: base = 0x1D7E2
        case .monospace: base = 0x1D7F6
        case .italic, .roman, .boldItalic, .script, .fraktur: return String(original)
        }
        let scalar = Unicode.Scalar(base + offset) ?? "?"
        return String(Character(scalar))
    }

    /// The letters of this alphabet that Unicode encodes outside the block (its "holes").
    private var holes: [Character: Unicode.Scalar] {
        switch self {
        case .italic: ["h": "\u{210E}"]
        case .script:
            [
                "B": "\u{212C}", "E": "\u{2130}", "F": "\u{2131}", "H": "\u{210B}", "I": "\u{2110}", "L": "\u{2112}",
                "M": "\u{2133}", "R": "\u{211B}", "e": "\u{212F}", "g": "\u{210A}", "o": "\u{2134}",
            ]
        case .fraktur: ["C": "\u{212D}", "H": "\u{210C}", "I": "\u{2111}", "R": "\u{211C}", "Z": "\u{2128}"]
        case .doubleStruck:
            ["C": "\u{2102}", "H": "\u{210D}", "N": "\u{2115}", "P": "\u{2119}", "Q": "\u{211A}", "R": "\u{211D}", "Z": "\u{2124}"]
        case .roman, .bold, .boldItalic, .sansSerif, .monospace: [:]
        }
    }

    /// The alphabet a font command selects.
    static func selected(by command: String) -> MathsAlphabet? {
        switch command {
        case "mathit": .italic
        case "mathrm": .roman
        case "mathbf": .bold
        case "boldsymbol", "bm": .boldItalic
        case "mathsf": .sansSerif
        case "mathtt": .monospace
        case "mathbb": .doubleStruck
        case "mathcal", "mathscr": .script
        case "mathfrak": .fraktur
        default: nil
        }
    }

    /// LaTeX2e's Greek letter commands and the `amsmath` variants: lower case as maths italic letters (U+1D6FC
    /// onwards), upper case upright (U+0391 onwards) as LaTeX sets them, and `\var` capitals in maths italic.
    ///
    /// LaTeX's `\epsilon` and `\phi` are the lunate and stroked forms (U+03F5, U+03D5) and `\varepsilon` and
    /// `\varphi` the ordinary ones, the reverse of Unicode's names, so each maps to the italic code point of the form
    /// LaTeX draws.
    static let greek: [String: String] = makeGreek()

    /// Builds `greek` from the code points of LaTeX's letters.
    private static func makeGreek() -> [String: String] {
        let small: [(String, UInt32)] = [
            ("alpha", 0x1D6FC), ("beta", 0x1D6FD), ("gamma", 0x1D6FE), ("delta", 0x1D6FF), ("epsilon", 0x1D716),
            ("varepsilon", 0x1D700), ("zeta", 0x1D701), ("eta", 0x1D702), ("theta", 0x1D703), ("vartheta", 0x1D717),
            ("iota", 0x1D704), ("kappa", 0x1D705), ("varkappa", 0x1D718), ("lambda", 0x1D706), ("mu", 0x1D707),
            ("nu", 0x1D708), ("xi", 0x1D709), ("omicron", 0x1D70A), ("pi", 0x1D70B), ("varpi", 0x1D71B), ("rho", 0x1D70C),
            ("varrho", 0x1D71A), ("sigma", 0x1D70E), ("varsigma", 0x1D70D), ("tau", 0x1D70F), ("upsilon", 0x1D710),
            ("phi", 0x1D719), ("varphi", 0x1D711), ("chi", 0x1D712), ("psi", 0x1D713), ("omega", 0x1D714),
        ]
        let capital: [(String, UInt32)] = [
            ("Gamma", 0x0393), ("Delta", 0x0394), ("Theta", 0x0398), ("Lambda", 0x039B), ("Xi", 0x039E), ("Pi", 0x03A0),
            ("Sigma", 0x03A3), ("Upsilon", 0x03A5), ("Phi", 0x03A6), ("Psi", 0x03A8), ("Omega", 0x03A9),
            ("varGamma", 0x1D6E4), ("varDelta", 0x1D6E5), ("varTheta", 0x1D6E9), ("varLambda", 0x1D6EC),
            ("varXi", 0x1D6EF), ("varPi", 0x1D6F1), ("varSigma", 0x1D6F4), ("varUpsilon", 0x1D6F6), ("varPhi", 0x1D6F7),
            ("varPsi", 0x1D6F9), ("varOmega", 0x1D6FA),
        ]
        var table: [String: String] = [:]
        for (name, value) in small + capital {
            if let scalar = Unicode.Scalar(value) {
                table[name] = String(Character(scalar))
            }
        }
        return table
    }
}
