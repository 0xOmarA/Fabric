/// The commands that stand for one symbol, a large operator or a named function, with the atom class TeX gives each
/// (plain TeX's `\mathchardef`s and LaTeX2e's `fontmath.ltx`, plus the `amsmath` names real rooms use).
///
/// A command missing from these tables, and from `MathsParser`'s constructs, is unknown: the parser refuses it and
/// the whole formula shows the sender's fallback. Macro-defining and file-reading commands (`\def`, `\newcommand`,
/// `\input`) are deliberately absent, which is how the security warning of `instant_messaging.md` is met.
enum MathsSymbols: Sendable {
    /// What a symbol command stands for.
    static func entry(for command: String) -> MathsSymbolEntry? {
        if let letter = MathsAlphabet.greek[command] {
            return .symbol(.ordinary, letter)
        }
        if let symbol = symbols[command] {
            return .symbol(symbol.kind, symbol.text)
        }
        if let symbol = largeOperators[command] {
            return .largeOperator(symbol.text, takesLimits: symbol.takesLimits)
        }
        if let name = operatorNames[command] {
            return .operatorName(name.text, takesLimits: name.takesLimits)
        }
        return nil
    }

    /// The class of a character typed directly in the source, after `MathsAlphabet` handled letters and digits.
    static func kind(ofCharacter character: Character) -> MathsCharacter? {
        switch character {
        case "+": .symbol(.binary, "+")
        case "-": .symbol(.binary, "\u{2212}")
        case "*": .symbol(.binary, "\u{2217}")
        case "=", "<", ">": .symbol(.relation, String(character))
        case ":": .symbol(.relation, ":")
        case "(", "[": .symbol(.opening, String(character))
        case ")", "]", "!", "?": .symbol(.closing, String(character))
        case ",", ";": .symbol(.punctuation, String(character))
        case ".", "/", "|", "@", "\"", "`": .symbol(.ordinary, String(character))
        case "#", "$", "&", "\\", "^", "_", "{", "}", "%", "~", "'": nil
        default: character.isASCII ? nil : .symbol(unicodeKinds[character] ?? .ordinary, String(character))
        }
    }

    /// The single-symbol commands: relations, binary operations, arrows, delimiters used as ordinary symbols and
    /// miscellaneous symbols.
    private static let symbols: [String: MathsSymbolRow] = makeSymbols()

    /// Builds `symbols` from the class tables.
    private static func makeSymbols() -> [String: MathsSymbolRow] {
        var table: [String: MathsSymbolRow] = [:]
        for (names, text) in relations {
            for name in names {
                table[name] = MathsSymbolRow(kind: .relation, text: text)
            }
        }
        for (names, text) in binaries {
            for name in names {
                table[name] = MathsSymbolRow(kind: .binary, text: text)
            }
        }
        for (names, text) in ordinaries {
            for name in names {
                table[name] = MathsSymbolRow(kind: .ordinary, text: text)
            }
        }
        for (name, text) in openings {
            table[name] = MathsSymbolRow(kind: .opening, text: text)
        }
        for (name, text) in closings {
            table[name] = MathsSymbolRow(kind: .closing, text: text)
        }
        table["colon"] = MathsSymbolRow(kind: .punctuation, text: ":")
        table["ldotp"] = MathsSymbolRow(kind: .punctuation, text: ".")
        table["cdotp"] = MathsSymbolRow(kind: .punctuation, text: "\u{22C5}")
        return table
    }

    /// Relations (class 3 of TeX's mathcodes).
    private static let relations: [([String], String)] = [
        (["le", "leq"], "\u{2264}"), (["ge", "geq"], "\u{2265}"), (["ne", "neq"], "\u{2260}"), (["equiv"], "\u{2261}"),
        (["approx"], "\u{2248}"), (["sim"], "\u{223C}"), (["simeq"], "\u{2243}"), (["cong"], "\u{2245}"),
        (["propto"], "\u{221D}"), (["in"], "\u{2208}"), (["notin"], "\u{2209}"), (["ni", "owns"], "\u{220B}"),
        (["subset"], "\u{2282}"), (["supset"], "\u{2283}"), (["subseteq"], "\u{2286}"), (["supseteq"], "\u{2287}"),
        (["sqsubseteq"], "\u{2291}"), (["sqsupseteq"], "\u{2292}"), (["ll"], "\u{226A}"), (["gg"], "\u{226B}"),
        (["prec"], "\u{227A}"), (["succ"], "\u{227B}"), (["preceq"], "\u{2AAF}"), (["succeq"], "\u{2AB0}"),
        (["perp"], "\u{22A5}"), (["parallel"], "\u{2225}"), (["mid"], "\u{2223}"), (["vdash"], "\u{22A2}"),
        (["dashv"], "\u{22A3}"), (["models"], "\u{22A8}"), (["doteq"], "\u{2250}"), (["asymp"], "\u{224D}"),
        (["bowtie"], "\u{22C8}"), (["smile"], "\u{2323}"), (["frown"], "\u{2322}"), (["to", "rightarrow"], "\u{2192}"),
        (["gets", "leftarrow"], "\u{2190}"), (["leftrightarrow"], "\u{2194}"), (["Rightarrow"], "\u{21D2}"),
        (["Leftarrow"], "\u{21D0}"), (["Leftrightarrow"], "\u{21D4}"), (["iff", "Longleftrightarrow"], "\u{27FA}"),
        (["implies", "Longrightarrow"], "\u{27F9}"), (["impliedby", "Longleftarrow"], "\u{27F8}"),
        (["longrightarrow"], "\u{27F6}"), (["longleftarrow"], "\u{27F5}"), (["longleftrightarrow"], "\u{27F7}"),
        (["mapsto"], "\u{21A6}"), (["longmapsto"], "\u{27FC}"), (["hookrightarrow"], "\u{21AA}"),
        (["hookleftarrow"], "\u{21A9}"), (["uparrow"], "\u{2191}"), (["downarrow"], "\u{2193}"),
        (["updownarrow"], "\u{2195}"), (["Uparrow"], "\u{21D1}"), (["Downarrow"], "\u{21D3}"),
        (["Updownarrow"], "\u{21D5}"), (["nearrow"], "\u{2197}"), (["searrow"], "\u{2198}"), (["swarrow"], "\u{2199}"),
        (["nwarrow"], "\u{2196}"), (["rightharpoonup"], "\u{21C0}"), (["rightharpoondown"], "\u{21C1}"),
        (["leftharpoonup"], "\u{21BC}"), (["leftharpoondown"], "\u{21BD}"), (["rightleftharpoons"], "\u{21CC}"),
        (["leadsto"], "\u{21DD}"), (["nleq"], "\u{2270}"), (["ngeq"], "\u{2271}"), (["subsetneq"], "\u{228A}"),
        (["supsetneq"], "\u{228B}"), (["approxeq"], "\u{224A}"), (["lesssim"], "\u{2272}"), (["gtrsim"], "\u{2273}"),
        (["leqslant"], "\u{2A7D}"), (["geqslant"], "\u{2A7E}"), (["coloneqq"], "\u{2254}"), (["triangleq"], "\u{225C}"),
    ]

    /// Binary operations (class 2).
    private static let binaries: [([String], String)] = [
        (["pm"], "\u{00B1}"), (["mp"], "\u{2213}"), (["times"], "\u{00D7}"), (["div"], "\u{00F7}"), (["cdot"], "\u{22C5}"),
        (["ast"], "\u{2217}"), (["star"], "\u{22C6}"), (["circ"], "\u{2218}"), (["bullet"], "\u{2219}"),
        (["cap"], "\u{2229}"), (["cup"], "\u{222A}"), (["uplus"], "\u{228E}"), (["sqcap"], "\u{2293}"),
        (["sqcup"], "\u{2294}"), (["vee", "lor"], "\u{2228}"), (["wedge", "land"], "\u{2227}"),
        (["setminus"], "\u{2216}"), (["wr"], "\u{2240}"), (["diamond"], "\u{22C4}"), (["bigtriangleup"], "\u{25B3}"),
        (["bigtriangledown"], "\u{25BD}"), (["triangleleft"], "\u{25C3}"), (["triangleright"], "\u{25B9}"),
        (["oplus"], "\u{2295}"), (["ominus"], "\u{2296}"), (["otimes"], "\u{2297}"), (["oslash"], "\u{2298}"),
        (["odot"], "\u{2299}"), (["bigcirc"], "\u{25EF}"), (["dagger"], "\u{2020}"), (["ddagger"], "\u{2021}"),
        (["amalg"], "\u{2A3F}"), (["lhd"], "\u{22B2}"), (["rhd"], "\u{22B3}"), (["unlhd"], "\u{22B4}"),
        (["unrhd"], "\u{22B5}"),
    ]

    /// Ordinary symbols (class 0), and the delimiter commands used as symbols outside `\left` and `\right`.
    private static let ordinaries: [([String], String)] = [
        (["infty"], "\u{221E}"), (["partial"], "\u{1D715}"), (["nabla"], "\u{2207}"), (["forall"], "\u{2200}"),
        (["exists"], "\u{2203}"), (["nexists"], "\u{2204}"), (["neg", "lnot"], "\u{00AC}"), (["emptyset"], "\u{2205}"),
        (["varnothing"], "\u{2300}"), (["aleph"], "\u{2135}"), (["beth"], "\u{2136}"), (["hbar"], "\u{210F}"),
        (["ell"], "\u{2113}"), (["wp"], "\u{2118}"), (["Re"], "\u{211C}"), (["Im"], "\u{2111}"), (["prime"], "\u{2032}"),
        (["angle"], "\u{2220}"), (["triangle"], "\u{25B3}"), (["top"], "\u{22A4}"), (["bot"], "\u{22A5}"),
        (["flat"], "\u{266D}"), (["natural"], "\u{266E}"), (["sharp"], "\u{266F}"), (["clubsuit"], "\u{2663}"),
        (["diamondsuit"], "\u{2662}"), (["heartsuit"], "\u{2661}"), (["spadesuit"], "\u{2660}"), (["imath"], "\u{1D6A4}"),
        (["jmath"], "\u{1D6A5}"), (["surd"], "\u{221A}"), (["ldots", "dots", "dotsc", "dotso"], "\u{2026}"),
        (["cdots", "dotsb", "dotsm"], "\u{22EF}"), (["vdots"], "\u{22EE}"), (["ddots"], "\u{22F1}"),
        (["backslash"], "\\"), (["|", "Vert"], "\u{2016}"), (["vert"], "|"), (["#"], "#"), (["$"], "$"), (["%"], "%"),
        (["&"], "&"), (["_"], "_"), (["Box", "square"], "\u{25A1}"), (["blacksquare"], "\u{25A0}"),
        (["checkmark"], "\u{2713}"), (["mho"], "\u{2127}"), (["complement"], "\u{2201}"), (["therefore"], "\u{2234}"),
        (["because"], "\u{2235}"), (["degree"], "\u{00B0}"), (["S"], "\u{00A7}"), (["P"], "\u{00B6}"),
        (["dag"], "\u{2020}"), (["ddag"], "\u{2021}"), (["copyright"], "\u{00A9}"), (["pounds"], "\u{00A3}"),
        (["lozenge"], "\u{25CA}"),
    ]

    /// Opening delimiters used as symbols.
    private static let openings: [(String, String)] = [
        ("{", "{"), ("lbrace", "{"), ("langle", "\u{27E8}"), ("lfloor", "\u{230A}"), ("lceil", "\u{2308}"),
        ("lbrack", "["), ("lvert", "|"), ("lVert", "\u{2016}"), ("lgroup", "\u{27EE}"),
    ]

    /// Closing delimiters used as symbols.
    private static let closings: [(String, String)] = [
        ("}", "}"), ("rbrace", "}"), ("rangle", "\u{27E9}"), ("rfloor", "\u{230B}"), ("rceil", "\u{2309}"),
        ("rbrack", "]"), ("rvert", "|"), ("rVert", "\u{2016}"), ("rgroup", "\u{27EF}"),
    ]

    /// Large operators (class 1) and whether they take limits above and below in display style; integrals do not.
    private static let largeOperators: [String: MathsLargeOperatorRow] = [
        "sum": MathsLargeOperatorRow(text: "\u{2211}", takesLimits: true),
        "prod": MathsLargeOperatorRow(text: "\u{220F}", takesLimits: true),
        "coprod": MathsLargeOperatorRow(text: "\u{2210}", takesLimits: true),
        "bigcup": MathsLargeOperatorRow(text: "\u{22C3}", takesLimits: true),
        "bigcap": MathsLargeOperatorRow(text: "\u{22C2}", takesLimits: true),
        "bigvee": MathsLargeOperatorRow(text: "\u{22C1}", takesLimits: true),
        "bigwedge": MathsLargeOperatorRow(text: "\u{22C0}", takesLimits: true),
        "bigoplus": MathsLargeOperatorRow(text: "\u{2A01}", takesLimits: true),
        "bigotimes": MathsLargeOperatorRow(text: "\u{2A02}", takesLimits: true),
        "bigodot": MathsLargeOperatorRow(text: "\u{2A00}", takesLimits: true),
        "biguplus": MathsLargeOperatorRow(text: "\u{2A04}", takesLimits: true),
        "bigsqcup": MathsLargeOperatorRow(text: "\u{2A06}", takesLimits: true),
        "int": MathsLargeOperatorRow(text: "\u{222B}", takesLimits: false),
        "iint": MathsLargeOperatorRow(text: "\u{222C}", takesLimits: false),
        "iiint": MathsLargeOperatorRow(text: "\u{222D}", takesLimits: false),
        "oint": MathsLargeOperatorRow(text: "\u{222E}", takesLimits: false),
        "oiint": MathsLargeOperatorRow(text: "\u{222F}", takesLimits: false),
    ]

    /// Named functions, set upright as large operators, and whether they take limits in display style (`\lim_{x \to 0}`).
    private static let operatorNames: [String: MathsLargeOperatorRow] = makeOperatorNames()

    /// Builds `operatorNames`: the functions set beside, then those that take limits.
    private static func makeOperatorNames() -> [String: MathsLargeOperatorRow] {
        let beside = [
            "arccos", "arcsin", "arctan", "arg", "cos", "cosh", "cot", "coth", "csc", "deg", "dim", "exp", "hom", "ker",
            "lg", "ln", "log", "sec", "sin", "sinh", "tan", "tanh",
        ]
        let limits = ["det", "gcd", "inf", "lim", "liminf", "limsup", "max", "min", "Pr", "sup"]
        var table: [String: MathsLargeOperatorRow] = [:]
        for name in beside {
            table[name] = MathsLargeOperatorRow(text: name, takesLimits: false)
        }
        for name in limits {
            table[name] = MathsLargeOperatorRow(text: name, takesLimits: true)
        }
        table["liminf"] = MathsLargeOperatorRow(text: "lim inf", takesLimits: true)
        table["limsup"] = MathsLargeOperatorRow(text: "lim sup", takesLimits: true)
        return table
    }

    /// The class of non-ASCII symbols typed directly, so `a ≤ b` spaces like `a \le b`.
    private static let unicodeKinds: [Character: MathsAtomKind] = makeUnicodeKinds()

    /// Builds `unicodeKinds` from the relation, binary and operator tables.
    private static func makeUnicodeKinds() -> [Character: MathsAtomKind] {
        var table: [Character: MathsAtomKind] = [:]
        for (_, text) in relations {
            if let character = text.first, text.count == 1 {
                table[character] = .relation
            }
        }
        for (_, text) in binaries {
            if let character = text.first, text.count == 1 {
                table[character] = .binary
            }
        }
        for row in largeOperators.values {
            if let character = row.text.first {
                table[character] = .largeOperator
            }
        }
        table["\u{2212}"] = .binary
        return table
    }
}

/// What a symbol command stands for.
enum MathsSymbolEntry: Hashable, Sendable {
    /// One symbol of a class.
    case symbol(MathsAtomKind, String)
    /// A large operator symbol.
    case largeOperator(String, takesLimits: Bool)
    /// A named function.
    case operatorName(String, takesLimits: Bool)
}

/// What a character typed in the source stands for.
enum MathsCharacter: Hashable, Sendable {
    /// One symbol of a class.
    case symbol(MathsAtomKind, String)
}

/// A row of the symbol table.
private struct MathsSymbolRow: Sendable {
    /// The atom class.
    let kind: MathsAtomKind
    /// The code points.
    let text: String
}

/// A row of the large operator and named function tables.
private struct MathsLargeOperatorRow: Sendable {
    /// The code points or the name.
    let text: String
    /// Whether display style puts the scripts above and below.
    let takesLimits: Bool
}
