import Testing

@testable import FabricTextLayout

/// The commands that stand for letters and symbols map to the Unicode code points LaTeX draws (W12.6).
///
/// Oracle: the Unicode character names (`Unicode.Scalar.Properties.name`, from the standard library's copy of the
/// Unicode Character Database, which spells lambda LAMDA) of the letters LaTeX2e's `fontmath.ltx` and `amsmath`
/// define, never the typesetter's own table.
struct MathsSymbolTests {
    /// Every lower-case Greek command of LaTeX2e becomes its maths italic letter and every upper-case one its upright
    /// Greek capital; the `var` forms become the italic variant LaTeX draws (`\epsilon` is the lunate form and
    /// `\varepsilon` the ordinary one, the reverse of Unicode's naming, and so for `\phi`), and the `amsmath` `\var`
    /// capitals are italic. The typeset glyph shows the same code point.
    @Test func greekLettersMapToTheirCodePoints() throws {
        // Arrange
        let lower = [
            "alpha", "beta", "gamma", "delta", "zeta", "eta", "theta", "iota", "kappa", "lambda", "mu", "nu", "xi", "pi",
            "rho", "sigma", "tau", "upsilon", "chi", "psi", "omega",
        ]
        let upper = ["Gamma", "Delta", "Theta", "Lambda", "Xi", "Pi", "Sigma", "Upsilon", "Phi", "Psi", "Omega"]
        let unicodeName = { (name: String) in name.uppercased().replacing("LAMBDA", with: "LAMDA") }
        var expected: [String: String] = [:]
        for name in lower {
            expected[name] = "MATHEMATICAL ITALIC SMALL \(unicodeName(name))"
        }
        for name in upper {
            expected[name] = "GREEK CAPITAL LETTER \(unicodeName(name))"
            expected["var" + name] = "MATHEMATICAL ITALIC CAPITAL \(unicodeName(name))"
        }
        expected["epsilon"] = "MATHEMATICAL ITALIC EPSILON SYMBOL"
        expected["varepsilon"] = "MATHEMATICAL ITALIC SMALL EPSILON"
        expected["phi"] = "MATHEMATICAL ITALIC PHI SYMBOL"
        expected["varphi"] = "MATHEMATICAL ITALIC SMALL PHI"
        expected["vartheta"] = "MATHEMATICAL ITALIC THETA SYMBOL"
        expected["varpi"] = "MATHEMATICAL ITALIC PI SYMBOL"
        expected["varrho"] = "MATHEMATICAL ITALIC RHO SYMBOL"
        expected["varsigma"] = "MATHEMATICAL ITALIC SMALL FINAL SIGMA"
        expected["varkappa"] = "MATHEMATICAL ITALIC KAPPA SYMBOL"

        // Act
        let parsed = try expected.keys.sorted().map { name in (name, try Self.symbolText("\\" + name)) }
        let typeset = try MathsProbe.box(#"\alpha\Omega\varphi"#, mode: .inline)

        // Assert
        #expect(parsed.count == 21 + 11 * 2 + 9)
        for (name, text) in parsed {
            #expect(text.unicodeScalars.map { $0.properties.name ?? "?" } == [expected[name] ?? ""], "\\\(name)")
        }
        let shown = typeset.items.compactMap { item -> String? in
            if case .glyphs(let glyphs) = item { glyphs.text } else { nil }
        }
        #expect(shown.joined().unicodeScalars.map { $0.properties.name ?? "?" } == [
            "MATHEMATICAL ITALIC SMALL ALPHA", "GREEK CAPITAL LETTER OMEGA", "MATHEMATICAL ITALIC SMALL PHI",
        ])
    }

    /// The text of the one symbol atom `source` parses to.
    private static func symbolText(_ source: String) throws -> String {
        let list = try MathsParser.parse(source)
        guard list.nodes.count == 1, case .atom(let atom) = list.nodes.first, case .symbol(let glyph) = atom.nucleus else {
            throw MathsProbeError.glyphCount(source, list.nodes.count)
        }
        return glyph.text
    }
}
