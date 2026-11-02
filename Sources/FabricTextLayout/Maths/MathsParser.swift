/// Parses a `data-mx-maths` source (LaTeX maths mode) into a `MathsList`, all of it or nothing.
///
/// The grammar is TeX's maths mode for the commands `MathsSymbols` and this parser know: groups, scripts and primes,
/// fractions, roots, `\left…\right`, fixed-size delimiters, accents, over- and underlines, font alphabets, `\text`,
/// named operators, explicit spaces, style switches and the matrix, `cases`, `aligned` and `array` environments. Any
/// other command or environment, an unbalanced brace, a script with nothing to attach, a second superscript, an
/// alignment outside an environment or a source beyond the limits below throws, and the caller shows the sender's
/// fallback instead (`instant_messaging.md`: present the fallback for syntax the client cannot render).
///
/// The parser never expands macros and bounds its recursion, its output and its input, which is how it meets the
/// specification's warning about commands that could be security risks: no input can make it loop or grow without
/// bound.
struct MathsParser: Sendable {
    /// The longest source the typesetter accepts, in characters; longer formulas show their fallback.
    static let maximumLength = 4_096
    /// The deepest nesting of groups, scripts and constructs.
    static let maximumDepth = 32
    /// The most atoms and spaces one formula may hold.
    static let maximumNodes = 2_000

    /// The source's characters.
    private let characters: [Character]
    /// The next character to read.
    private var position = 0
    /// The current nesting depth.
    private var depth = 0
    /// Nodes made so far.
    private var nodeCount = 0

    /// A parser at the start of `source`.
    private init(_ source: String) {
        characters = Array(source)
    }

    /// The maths list of `source`.
    static func parse(_ source: String) throws(MathsParseError) -> MathsList {
        guard source.count <= maximumLength else {
            throw .tooLong
        }
        var parser = MathsParser(source)
        let parsed = try parser.list(until: .endOfInput)
        guard !parsed.list.nodes.isEmpty else {
            throw .empty
        }
        return parsed.list
    }

    // MARK: - Lists

    /// Parses items up to the end `context` expects and reports which end it met.
    private mutating func list(until context: MathsListContext) throws(MathsParseError) -> ParsedList {
        try descend()
        defer { depth -= 1 }
        var nodes: [MathsNode] = []
        while true {
            skipSpaces()
            guard let character = peek() else {
                guard case .endOfInput = context else {
                    throw .unbalancedBraces
                }
                return ParsedList(list: MathsList(nodes), end: .endOfInput)
            }
            switch character {
            case "}":
                position += 1
                guard context.closesAtBrace else {
                    throw .unbalancedBraces
                }
                return ParsedList(list: MathsList(nodes), end: .closingBrace)
            case "]" where context.endsAtBracket:
                position += 1
                return ParsedList(list: MathsList(nodes), end: .closingBracket)
            case "&":
                position += 1
                guard context.isCell else {
                    throw .misplacedAlignment
                }
                return ParsedList(list: MathsList(nodes), end: .cellEnd)
            case "^", "_":
                position += 1
                try attachScript(character == "^" ? .superscript : .`subscript`, to: &nodes, context: context)
            case "'":
                try attachPrimes(to: &nodes, context: context)
            case "%":
                skipComment()
            case "\\":
                if let end = try command(into: &nodes, context: context) {
                    return ParsedList(list: MathsList(nodes), end: end)
                }
            default:
                try self.character(character, into: &nodes, context: context)
            }
        }
    }

    /// Parses one character typed in the source.
    private mutating func character(
        _ character: Character, into nodes: inout [MathsNode], context: MathsListContext
    ) throws(MathsParseError) {
        position += 1
        if character == "{" {
            let inner = try list(until: .closingBraceIn(parent: context))
            try append(.atom(MathsAtom(kind: .ordinary, nucleus: .group(inner.list))), to: &nodes)
            return
        }
        if character == "~" {
            try append(.space(MathsSpace(amount: .em(1.0 / 3))), to: &nodes)
            return
        }
        if character.isASCII, character.isNumber {
            var digits = String(character)
            while let next = peek(), next.isASCII, next.isNumber || (next == "." && peek(offset: 1)?.isNumber == true) {
                digits.append(next)
                position += 1
            }
            let mapped = digits.map { context.alphabet.map($0) ?? String($0) }.joined()
            try append(.atom(MathsAtom(kind: .ordinary, nucleus: .symbol(MathsGlyphText(mapped)))), to: &nodes)
            return
        }
        if let mapped = context.alphabet.map(character) {
            try append(.atom(MathsAtom(kind: .ordinary, nucleus: .symbol(MathsGlyphText(mapped)))), to: &nodes)
            return
        }
        guard case .symbol(let kind, let text) = MathsSymbols.kind(ofCharacter: character) else {
            throw .unexpectedCharacter(String(character))
        }
        try append(symbolAtom(kind: kind, text: text), to: &nodes)
    }

    /// The atom of a symbol of `kind`; a large operator typed as a character takes limits like its command.
    private func symbolAtom(kind: MathsAtomKind, text: String) -> MathsNode {
        switch kind {
        case .largeOperator: .atom(MathsAtom(kind: .largeOperator, nucleus: .largeSymbol(MathsGlyphText(text))))
        case .ordinary, .binary, .relation, .opening, .closing, .punctuation, .inner:
            .atom(MathsAtom(kind: kind, nucleus: .symbol(MathsGlyphText(text))))
        }
    }

    // MARK: - Scripts

    /// Attaches a superscript or subscript to the last atom, or to an empty one when there is none (`^2` at the start,
    /// after a space or a style switch).
    private mutating func attachScript(
        _ kind: MathsScriptKind, to nodes: inout [MathsNode], context: MathsListContext
    ) throws(MathsParseError) {
        let script = try argument(context: context)
        try attach(kind, script, to: &nodes)
    }

    /// Attaches primes: `f'` is `f^{\prime}`, and a superscript that follows joins them (`f'^2` is `f^{\prime 2}`).
    private mutating func attachPrimes(to nodes: inout [MathsNode], context: MathsListContext) throws(MathsParseError) {
        var primes: [MathsNode] = []
        while peek() == "'" {
            position += 1
            primes.append(.atom(MathsAtom(kind: .ordinary, nucleus: .symbol(MathsGlyphText("\u{2032}")))))
        }
        skipSpaces()
        if peek() == "^" {
            position += 1
            primes += try argument(context: context).nodes
        }
        try attach(.superscript, MathsList(primes), to: &nodes)
    }

    /// Puts `script` on the last atom of `nodes`, refusing a second script of the same kind.
    private func attach(_ kind: MathsScriptKind, _ script: MathsList, to nodes: inout [MathsNode]) throws(MathsParseError) {
        var atom: MathsAtom
        if case .atom(let last) = nodes.last {
            atom = last
            nodes.removeLast()
        } else {
            atom = MathsAtom(kind: .ordinary, nucleus: .group(.empty))
        }
        switch (atom.scripts, kind) {
        case (.none, .superscript): atom.scripts = .superscript(script)
        case (.none, .`subscript`): atom.scripts = .`subscript`(script)
        case (.`subscript`(let lowered), .superscript): atom.scripts = .both(superscript: script, subscript: lowered)
        case (.superscript(let superscript), .`subscript`): atom.scripts = .both(superscript: superscript, subscript: script)
        case (.superscript, .superscript), (.both, .superscript): throw .doubleSuperscript
        case (.`subscript`, .`subscript`), (.both, .`subscript`): throw .doubleSubscript
        }
        nodes.append(.atom(atom))
    }

    // MARK: - Arguments

    /// One argument: a braced group, or a single character or symbol command (`\frac12`, `x^\alpha`).
    private mutating func argument(context: MathsListContext) throws(MathsParseError) -> MathsList {
        try descend()
        defer { depth -= 1 }
        skipSpaces()
        guard let next = peek() else {
            throw .missingArgument
        }
        switch next {
        case "{":
            position += 1
            return try list(until: .closingBraceIn(parent: context)).list
        case "}", "^", "_", "&", "'", "%":
            throw .missingArgument
        default:
            var nodes: [MathsNode] = []
            if next == "\\" {
                guard try command(into: &nodes, context: .argumentIn(parent: context)) == nil else {
                    throw .missingArgument
                }
            } else {
                try character(next, into: &nodes, context: context)
            }
            guard !nodes.isEmpty else {
                throw .missingArgument
            }
            return MathsList(nodes)
        }
    }

    /// A braced argument read as raw text (`\text{a b}`, `\begin{matrix}`): spaces kept, the escapes `\{`, `\}`,
    /// `\_`, `\#`, `\$`, `\%`, `\&` and `\ ` resolved, any other command refused.
    private mutating func rawArgument() throws(MathsParseError) -> String {
        skipSpaces()
        guard peek() == "{" else {
            throw .missingArgument
        }
        position += 1
        var text = ""
        var nesting = 0
        while let next = peek() {
            position += 1
            switch next {
            case "{":
                nesting += 1
            case "}":
                guard nesting > 0 else {
                    return text
                }
                nesting -= 1
            case "\\":
                guard let escaped = peek(), "{}_#$%& ".contains(escaped) else {
                    throw .unknownCommand(readCommandName())
                }
                position += 1
                text.append(escaped)
            case "$", "^", "_":
                throw .unexpectedCharacter(String(next))
            default:
                text.append(next)
            }
        }
        throw .unbalancedBraces
    }

    /// The optional `[…]` index of `\sqrt`.
    private mutating func radicalIndex(context: MathsListContext) throws(MathsParseError) -> MathsRadicalIndex {
        skipSpaces()
        guard peek() == "[" else {
            return .none
        }
        position += 1
        return .present(try list(until: .closingBracketIn(parent: context)).list)
    }

    // MARK: - Commands

    /// Parses one command and appends what it makes; returns the end of the list when the command ends it
    /// (`\right`, `\middle`, `\\`, `\end`).
    private mutating func command(
        into nodes: inout [MathsNode], context: MathsListContext
    ) throws(MathsParseError) -> MathsListEnd? {
        position += 1
        let name = readCommandName()
        switch name {
        case "":
            throw .unknownCommand("\\")
        case "\\", "cr":
            guard context.isCell else {
                throw .misplacedAlignment
            }
            return .rowEnd
        case "right":
            guard context.endsAtRight else {
                throw .unmatchedDelimiter
            }
            return .right(try delimiter())
        case "middle":
            guard context.endsAtRight else {
                throw .unmatchedDelimiter
            }
            return .middle(try delimiter())
        case "end":
            let environment = try rawArgument()
            guard case .cell(let open, _) = context, open == environment else {
                throw .unknownEnvironment(environment)
            }
            return .environmentEnd
        case "left":
            try append(.atom(MathsAtom(kind: .inner, nucleus: .delimited(try delimited(context: context)))), to: &nodes)
        case "begin":
            try append(.atom(try environment(context: context)), to: &nodes)
        case "limits", "nolimits":
            guard case .atom(var atom) = nodes.last, atom.kind == .largeOperator else {
                throw .misplacedLimits
            }
            atom.limits = name == "limits" ? .above : .beside
            nodes[nodes.count - 1] = .atom(atom)
        default:
            try append(try construct(name, context: context), to: &nodes)
        }
        return nil
    }

    /// The node of a command that neither ends a list nor opens an environment.
    private mutating func construct(_ name: String, context: MathsListContext) throws(MathsParseError) -> MathsNode {
        if let space = Self.spaces[name] {
            return .space(MathsSpace(amount: space))
        }
        if let style = Self.styles[name] {
            return .style(style)
        }
        if let alphabet = MathsAlphabet.selected(by: name) {
            return .atom(MathsAtom(kind: .ordinary, nucleus: .group(try argument(context: context.with(alphabet)))))
        }
        if let accent = Self.accents[name] {
            return .atom(MathsAtom(kind: .ordinary, nucleus: .accent(accent, try argument(context: context))))
        }
        if let step = Self.delimiterSteps[name] {
            let delimiter = try delimiter()
            let kind: MathsAtomKind = name.hasSuffix("l") ? .opening : name.hasSuffix("r") ? .closing : name.hasSuffix("m") ? .relation : .ordinary
            return .atom(MathsAtom(kind: kind, nucleus: .sizedDelimiter(delimiter, step)))
        }
        if let kind = Self.classCommands[name] {
            return .atom(MathsAtom(kind: kind, nucleus: .group(try argument(context: context))))
        }
        switch name {
        case "frac", "dfrac", "tfrac", "cfrac", "binom", "dbinom", "tbinom":
            return .atom(MathsAtom(kind: .inner, nucleus: .fraction(try fraction(name, context: context))))
        case "sqrt":
            let index = try radicalIndex(context: context)
            let radicand = try argument(context: context)
            return .atom(MathsAtom(kind: .ordinary, nucleus: .radical(MathsRadical(index: index, radicand: radicand))))
        case "overline", "underline":
            return .atom(MathsAtom(kind: .ordinary, nucleus: .line(name == "overline" ? .over : .under, try argument(context: context))))
        case "text", "textrm", "textnormal", "textup", "mbox", "textsf", "texttt", "textit", "textbf", "emph":
            let weight: FontWeight = name == "textbf" ? .bold : .regular
            let slant: FontSlant = name == "textit" || name == "emph" ? .italic : .upright
            return .atom(MathsAtom(kind: .ordinary, nucleus: .symbol(MathsGlyphText(try rawArgument(), weight: weight, slant: slant))))
        case "operatorname", "operatorname*":
            let operatorName = try rawArgument()
            guard !operatorName.isEmpty else {
                throw .missingArgument
            }
            return .atom(MathsAtom(
                kind: .largeOperator, nucleus: .operatorName(operatorName), limits: name.hasSuffix("*") ? .above : .beside))
        case "bmod":
            return .atom(MathsAtom(kind: .binary, nucleus: .operatorName("mod")))
        case "pmod":
            let argument = try argument(context: context)
            return .atom(MathsAtom(kind: .ordinary, nucleus: .group(MathsList(
                [.space(MathsSpace(amount: .em(1))), .atom(MathsAtom(kind: .opening, nucleus: .symbol(MathsGlyphText("(")))),
                 .atom(MathsAtom(kind: .ordinary, nucleus: .operatorName("mod"))), .space(MathsSpace(amount: .mu(6))),
                 .atom(MathsAtom(kind: .ordinary, nucleus: .group(argument))),
                 .atom(MathsAtom(kind: .closing, nucleus: .symbol(MathsGlyphText(")"))))]))))
        case "not":
            return try negated(context: context)
        default:
            return try symbol(name)
        }
    }

    /// A symbol, large operator or named function command.
    private func symbol(_ name: String) throws(MathsParseError) -> MathsNode {
        switch MathsSymbols.entry(for: name) {
        case .symbol(let kind, let text):
            return symbolAtom(kind: kind, text: text)
        case .largeOperator(let text, let takesLimits):
            return .atom(MathsAtom(kind: .largeOperator, nucleus: .largeSymbol(MathsGlyphText(text)), limits: takesLimits ? .automatic : .beside))
        case .operatorName(let text, let takesLimits):
            return .atom(MathsAtom(kind: .largeOperator, nucleus: .operatorName(text), limits: takesLimits ? .automatic : .beside))
        case nil:
            throw .unknownCommand(name)
        }
    }

    /// `\not` before a relation: the relation with U+0338 COMBINING LONG SOLIDUS OVERLAY.
    private mutating func negated(context: MathsListContext) throws(MathsParseError) -> MathsNode {
        let negated = try argument(context: context)
        guard negated.nodes.count == 1, case .atom(let atom) = negated.nodes.first, case .symbol(let glyph) = atom.nucleus else {
            throw .missingArgument
        }
        return .atom(MathsAtom(kind: .relation, nucleus: .symbol(MathsGlyphText(glyph.text + "\u{0338}"))))
    }

    /// `\frac` and its relatives.
    private mutating func fraction(_ name: String, context: MathsListContext) throws(MathsParseError) -> MathsFraction {
        let numerator = try argument(context: context)
        let denominator = try argument(context: context)
        let binomial = name.hasSuffix("binom")
        let style: MathsFractionStyle =
            switch name {
            case "dfrac", "cfrac", "dbinom": .display
            case "tfrac", "tbinom": .text
            default: .inherited
            }
        return MathsFraction(
            numerator: numerator, denominator: denominator, bar: binomial ? .none : .rule, style: style,
            delimiters: binomial ? .parentheses : .none)
    }

    /// A `\left` group up to its `\right`, split at its `\middle` delimiters.
    private mutating func delimited(context: MathsListContext) throws(MathsParseError) -> MathsDelimited {
        let left = try delimiter()
        var parts: [MathsList] = []
        var middles: [MathsDelimiter] = []
        while true {
            let parsed = try list(until: .rightIn(parent: context))
            parts.append(parsed.list)
            switch parsed.end {
            case .middle(let middle):
                middles.append(middle)
            case .right(let right):
                return MathsDelimited(left: left, parts: parts, middles: middles, right: right)
            case .endOfInput, .closingBrace, .closingBracket, .cellEnd, .rowEnd, .environmentEnd:
                throw .unmatchedDelimiter
            }
        }
    }

    /// The delimiter after `\left`, `\right`, `\middle` or `\big`.
    private mutating func delimiter() throws(MathsParseError) -> MathsDelimiter {
        skipSpaces()
        guard let next = peek() else {
            throw .missingArgument
        }
        position += 1
        let name: String
        if next == "\\" {
            name = "\\" + readCommandName()
        } else {
            name = String(next)
        }
        guard let delimiter = Self.delimiters[name] else {
            throw .invalidDelimiter(name)
        }
        return delimiter
    }

    // MARK: - Environments

    /// A `\begin{…}` environment up to its `\end`: the matrices, `cases`, `aligned` and `array`.
    private mutating func environment(context: MathsListContext) throws(MathsParseError) -> MathsAtom {
        let name = try rawArgument()
        guard let shape = Self.environments[name] else {
            throw .unknownEnvironment(name)
        }
        let alignments: [MathsColumnAlignment]
        if case .array = shape.columns {
            alignments = try Self.columnAlignments(try rawArgument())
        } else {
            alignments = shape.columns.alignments
        }
        var rows: [[MathsList]] = []
        var row: [MathsList] = []
        while true {
            let cellContext = MathsListContext.cell(environment: name, alphabet: context.alphabet)
            var cell = try list(until: cellContext)
            if case .pairs = shape.spacing, row.count % 2 == 1 {
                cell = ParsedList(list: MathsList([.atom(MathsAtom(kind: .ordinary, nucleus: .group(.empty)))] + cell.list.nodes), end: cell.end)
            }
            row.append(cell.list)
            switch cell.end {
            case .cellEnd:
                continue
            case .rowEnd:
                rows.append(row)
                row = []
            case .environmentEnd:
                let lastIsEmpty = row.count == 1 && row.allSatisfy { $0.nodes.allSatisfy(Self.isEmptyGroup) }
                if !lastIsEmpty || rows.isEmpty {
                    rows.append(row)
                }
                return MathsAtom(
                    kind: .inner,
                    nucleus: .array(MathsArray(
                        rows: rows, alignments: alignments, cellStyle: shape.cellStyle, spacing: shape.spacing,
                        left: shape.left, right: shape.right)))
            case .endOfInput, .closingBrace, .closingBracket, .right, .middle:
                throw .unbalancedBraces
            }
        }
    }

    /// Whether `node` is the empty group `aligned` puts before a right-hand cell.
    private static func isEmptyGroup(_ node: MathsNode) -> Bool {
        if case .atom(let atom) = node, case .group(let list) = atom.nucleus, list.nodes.isEmpty, atom.scripts == .none {
            return true
        }
        return false
    }

    /// The column alignments of an `array` specification (`{lcr}`); rules (`|`) and other column types are refused.
    private static func columnAlignments(_ specification: String) throws(MathsParseError) -> [MathsColumnAlignment] {
        var alignments: [MathsColumnAlignment] = []
        for character in specification where !character.isWhitespace {
            switch character {
            case "l": alignments.append(.left)
            case "c": alignments.append(.center)
            case "r": alignments.append(.right)
            default: throw .unknownEnvironment("array{\(specification)}")
            }
        }
        guard !alignments.isEmpty else {
            throw .missingArgument
        }
        return alignments
    }

    // MARK: - Reading

    /// Reads a command's name after its backslash: a run of letters (with a trailing `*` for `\operatorname*`), or one
    /// other character.
    private mutating func readCommandName() -> String {
        guard let first = peek() else {
            return ""
        }
        guard first.isASCII, first.isLetter else {
            position += 1
            return String(first)
        }
        var name = ""
        while let next = peek(), next.isASCII, next.isLetter {
            name.append(next)
            position += 1
        }
        if name == "operatorname", peek() == "*" {
            position += 1
            name.append("*")
        }
        return name
    }

    /// The character at the read position plus `offset`, if any.
    private func peek(offset: Int = 0) -> Character? {
        let index = position + offset
        return index < characters.count ? characters[index] : nil
    }

    /// Skips whitespace, which maths mode ignores.
    private mutating func skipSpaces() {
        while let next = peek(), next.isWhitespace {
            position += 1
        }
    }

    /// Skips a `%` comment to the end of its line.
    private mutating func skipComment() {
        while let next = peek(), !next.isNewline {
            position += 1
        }
    }

    /// Enters one nesting level, refusing to go deeper than `maximumDepth`.
    private mutating func descend() throws(MathsParseError) {
        depth += 1
        guard depth <= Self.maximumDepth else {
            throw .tooDeep
        }
    }

    /// Appends a node, refusing to make more than `maximumNodes`.
    private mutating func append(_ node: MathsNode, to nodes: inout [MathsNode]) throws(MathsParseError) {
        nodeCount += 1
        guard nodeCount <= Self.maximumNodes else {
            throw .tooManyNodes
        }
        nodes.append(node)
    }

    // MARK: - Tables

    /// The explicit space commands.
    private static let spaces: [String: MathsSpaceAmount] = [
        ",": .mu(3), "thinspace": .mu(3), ":": .mu(4), ">": .mu(4), "medspace": .mu(4), ";": .mu(5), "thickspace": .mu(5),
        "!": .mu(-3), "negthinspace": .mu(-3), "negmedspace": .mu(-4), "negthickspace": .mu(-5), " ": .em(1.0 / 3),
        "quad": .em(1), "qquad": .em(2), "enspace": .em(0.5),
    ]

    /// The style switches.
    private static let styles: [String: MathsStyleSwitch] = [
        "displaystyle": .display, "textstyle": .text, "scriptstyle": .script, "scriptscriptstyle": .scriptScript,
    ]

    /// The accent commands.
    private static let accents: [String: MathsAccent] = [
        "hat": .hat, "widehat": .wideHat, "check": .check, "tilde": .tilde, "widetilde": .wideTilde, "acute": .acute,
        "grave": .grave, "dot": .dot, "ddot": .doubleDot, "breve": .breve, "bar": .bar, "vec": .vector, "mathring": .ring,
    ]

    /// The fixed-size delimiter commands.
    private static let delimiterSteps: [String: MathsDelimiterStep] = makeDelimiterSteps()

    /// Builds `delimiterSteps`: each size with its plain, `l`, `r` and `m` forms.
    private static func makeDelimiterSteps() -> [String: MathsDelimiterStep] {
        var table: [String: MathsDelimiterStep] = [:]
        for (base, step) in [("big", MathsDelimiterStep.big), ("Big", .bigger), ("bigg", .biggest), ("Bigg", .huge)] {
            for suffix in ["", "l", "r", "m"] {
                table[base + suffix] = step
            }
        }
        return table
    }

    /// The commands that give their argument an atom class (`\mathrel{…}`).
    private static let classCommands: [String: MathsAtomKind] = [
        "mathord": .ordinary, "mathop": .largeOperator, "mathbin": .binary, "mathrel": .relation, "mathopen": .opening,
        "mathclose": .closing, "mathpunct": .punctuation, "mathinner": .inner,
    ]

    /// What may follow `\left`, `\right`, `\middle` and `\big`.
    private static let delimiters: [String: MathsDelimiter] = [
        ".": .null, "(": .leftParenthesis, ")": .rightParenthesis, "[": .leftBracket, "]": .rightBracket,
        "\\lbrack": .leftBracket, "\\rbrack": .rightBracket, "\\{": .leftBrace, "\\}": .rightBrace, "\\lbrace": .leftBrace,
        "\\rbrace": .rightBrace, "\\langle": .leftAngle, "\\rangle": .rightAngle, "<": .leftAngle, ">": .rightAngle,
        "|": .bar, "\\vert": .bar, "\\lvert": .bar, "\\rvert": .bar, "\\|": .doubleBar, "\\Vert": .doubleBar,
        "\\lVert": .doubleBar, "\\rVert": .doubleBar, "\\lfloor": .leftFloor, "\\rfloor": .rightFloor,
        "\\lceil": .leftCeiling, "\\rceil": .rightCeiling, "/": .slash, "\\backslash": .backslash,
        "\\uparrow": .upArrow, "\\downarrow": .downArrow, "\\updownarrow": .upDownArrow, "\\Uparrow": .doubleUpArrow,
        "\\Downarrow": .doubleDownArrow, "\\Updownarrow": .doubleUpDownArrow,
    ]

    /// The environments the typesetter sets.
    private static let environments: [String: MathsEnvironmentShape] = [
        "matrix": .matrix(.null, .null), "smallmatrix": .matrix(.null, .null),
        "pmatrix": .matrix(.leftParenthesis, .rightParenthesis), "bmatrix": .matrix(.leftBracket, .rightBracket),
        "Bmatrix": .matrix(.leftBrace, .rightBrace), "vmatrix": .matrix(.bar, .bar), "Vmatrix": .matrix(.doubleBar, .doubleBar),
        "cases": MathsEnvironmentShape(
            columns: .fixed([.left, .left]), cellStyle: .text, spacing: .uniform(1), left: .leftBrace, right: .null),
        "aligned": .aligned, "align": .aligned, "align*": .aligned, "split": .aligned,
        "gathered": MathsEnvironmentShape(columns: .fixed([.center]), cellStyle: .display, spacing: .uniform(1), left: .null, right: .null),
        "array": MathsEnvironmentShape(columns: .array, cellStyle: .text, spacing: .uniform(1), left: .null, right: .null),
    ]
}

/// Why a source could not be parsed; the formula then shows its fallback.
enum MathsParseError: Error, Hashable {
    /// The source is empty or only whitespace.
    case empty
    /// The source is longer than `MathsParser.maximumLength`.
    case tooLong
    /// Groups and constructs nest deeper than `MathsParser.maximumDepth`.
    case tooDeep
    /// The formula holds more than `MathsParser.maximumNodes` items.
    case tooManyNodes
    /// A command the typesetter does not know.
    case unknownCommand(String)
    /// An environment the typesetter does not set, or an `\end` that closes another.
    case unknownEnvironment(String)
    /// A `{` without its `}`, or a `}` without its `{`.
    case unbalancedBraces
    /// A command or script without its argument.
    case missingArgument
    /// A second superscript on one atom.
    case doubleSuperscript
    /// A second subscript on one atom.
    case doubleSubscript
    /// `&` or `\\` outside an environment.
    case misplacedAlignment
    /// `\limits` or `\nolimits` after something that is not a large operator.
    case misplacedLimits
    /// `\left` without `\right`, or `\right` or `\middle` without `\left`.
    case unmatchedDelimiter
    /// Something after `\left`, `\right` or `\big` that is not a delimiter.
    case invalidDelimiter(String)
    /// A character maths mode does not accept (`#`, `$`, a control character).
    case unexpectedCharacter(String)
}

/// The list being parsed and the font alphabet its letters take.
indirect enum MathsListContext: Sendable {
    /// The whole formula.
    case endOfInput
    /// A braced group, inside `parent`.
    case closingBraceIn(parent: MathsListContext)
    /// A `\sqrt[…]` index, inside `parent`.
    case closingBracketIn(parent: MathsListContext)
    /// A `\left` group's part, inside `parent`.
    case rightIn(parent: MathsListContext)
    /// A single-token argument, inside `parent`.
    case argumentIn(parent: MathsListContext)
    /// A cell of an environment.
    case cell(environment: String, alphabet: MathsAlphabet)
    /// A list whose letters take `alphabet`, inside `parent`.
    case alphabet(MathsAlphabet, parent: MathsListContext)

    /// This context with its letters in `alphabet`.
    func with(_ alphabet: MathsAlphabet) -> MathsListContext {
        .alphabet(alphabet, parent: self)
    }

    /// The alphabet letters take here.
    var alphabet: MathsAlphabet {
        switch self {
        case .endOfInput: .italic
        case .cell(_, let alphabet), .alphabet(let alphabet, _): alphabet
        case .closingBraceIn(let parent), .closingBracketIn(let parent), .rightIn(let parent), .argumentIn(let parent):
            parent.alphabet
        }
    }

    /// Whether a `}` closes this list.
    var closesAtBrace: Bool {
        switch self {
        case .closingBraceIn: true
        case .alphabet(_, let parent): parent.closesAtBrace
        case .endOfInput, .closingBracketIn, .rightIn, .argumentIn, .cell: false
        }
    }

    /// Whether a `]` closes this list.
    var endsAtBracket: Bool {
        switch self {
        case .closingBracketIn: true
        case .alphabet(_, let parent): parent.endsAtBracket
        case .endOfInput, .closingBraceIn, .rightIn, .argumentIn, .cell: false
        }
    }

    /// Whether `\right` and `\middle` close this list.
    var endsAtRight: Bool {
        switch self {
        case .rightIn: true
        case .alphabet(_, let parent): parent.endsAtRight
        case .endOfInput, .closingBraceIn, .closingBracketIn, .argumentIn, .cell: false
        }
    }

    /// Whether `&`, `\\` and `\end` close this list.
    var isCell: Bool {
        switch self {
        case .cell: true
        case .alphabet(_, let parent): parent.isCell
        case .endOfInput, .closingBraceIn, .closingBracketIn, .rightIn, .argumentIn: false
        }
    }
}

/// What ended a list.
enum MathsListEnd: Sendable {
    /// The end of the source.
    case endOfInput
    /// A `}`.
    case closingBrace
    /// A `]` of a `\sqrt` index.
    case closingBracket
    /// `&`.
    case cellEnd
    /// `\\`.
    case rowEnd
    /// `\end{…}` of the open environment.
    case environmentEnd
    /// `\right` and its delimiter.
    case right(MathsDelimiter)
    /// `\middle` and its delimiter.
    case middle(MathsDelimiter)
}

/// A parsed list and what ended it.
struct ParsedList: Sendable {
    /// The list.
    let list: MathsList
    /// Its end.
    let end: MathsListEnd
}

/// Superscript or subscript.
enum MathsScriptKind: Sendable {
    /// `^`
    case superscript
    /// `_`
    case `subscript`
}

/// How an environment is set.
struct MathsEnvironmentShape: Sendable {
    /// Its columns.
    let columns: MathsEnvironmentColumns
    /// Its cells' style.
    let cellStyle: MathsArrayCellStyle
    /// The space between its columns.
    let spacing: MathsColumnSpacing
    /// Its opening delimiter.
    let left: MathsDelimiter
    /// Its closing delimiter.
    let right: MathsDelimiter

    /// A matrix between `left` and `right`: centred columns one em apart, cells in text style.
    static func matrix(_ left: MathsDelimiter, _ right: MathsDelimiter) -> MathsEnvironmentShape {
        MathsEnvironmentShape(columns: .fixed([.center]), cellStyle: .text, spacing: .uniform(1), left: left, right: right)
    }

    /// `aligned`: right- and left-aligned pairs of display-style columns, two ems between pairs.
    static let aligned = MathsEnvironmentShape(
        columns: .fixed([.right, .left]), cellStyle: .display, spacing: .pairs(gap: 2), left: .null, right: .null)
}

/// Where an environment's column alignments come from.
enum MathsEnvironmentColumns: Sendable {
    /// Fixed alignments, repeated: the last two alternate for `aligned`, the last repeats otherwise.
    case fixed([MathsColumnAlignment])
    /// Read from the `array` specification.
    case array

    /// The fixed alignments; `array`'s are read from its argument instead.
    var alignments: [MathsColumnAlignment] {
        switch self {
        case .fixed(let alignments): alignments
        case .array: [.center]
        }
    }
}
