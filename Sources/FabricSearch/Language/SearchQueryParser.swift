/// Reads query text into a `ParsedSearchQuery` (search spec 2.1 to 2.3).
///
/// Parsing never fails and never throws: every text gives a query, and what the grammar cannot use is ignored or
/// read as text, with a diagnostic (Q6). It never makes engine syntax: every word, phrase and value is a run of
/// the typed characters, split at white space, quotes, a leading `-`, a trailing `*` and a modifier's colon, and
/// nothing else (Q7, SEARCH-03). The work is linear in the length of the text.
///
/// Readings beyond the grammar's letter (each in the hand-in to the spec's author):
/// - A quote opens a phrase only where a clause or a modifier's value starts; inside a word it is a character
///   (`12"`, `say"hi`). `"`, `“`, `”` and `„` are quotes, since the Mac's text substitution may type the curly ones.
/// - A quote that is never closed runs to the end of the text (the phrase being typed).
/// - After a closing quote the next clause may start at once: `"a"b` is the phrase `a` and the word `b`.
/// - An `OR` with no clause on one side, and a second `OR` in a row, are ignored, as a lone `-` is (Q2).
/// - `--x` excludes the word `-x`; only the first `-` is the operator.
///
/// ```swift
/// SearchQueryParser.parse(#"-"marketing report" from:@ann deploy*"#, dates: context)
/// ```
package enum SearchQueryParser {
    /// The query `text` reads as, with dates read in `dates`.
    package static func parse(_ text: String, dates: QueryDateContext) -> ParsedSearchQuery {
        var parsing = SearchQueryParsing(text: text, dates: dates)
        return parsing.run()
    }
}

/// One run of the parser over one text; counts the scalars it visits, so tests can bound the work.
struct SearchQueryParsing {
    /// What the run has found so far, in text order.
    private enum Item {
        /// A clause.
        case clause(SearchClause)
        /// An `OR` operator candidate.
        case or(QueryTextSpan)
    }

    /// The text.
    private let text: String
    /// How dates are read.
    private let dates: QueryDateContext
    /// The text's scalars.
    private let scalars: [Unicode.Scalar]
    /// The UTF-16 offset of each scalar, and of the end.
    private let offsets: [Int]
    /// Scalars visited and copied so far.
    private(set) var work = 0
    /// The next scalar to read.
    private var index = 0
    /// Clauses and `OR`s found.
    private var items: [Item] = []
    /// Diagnostics found.
    private var diagnostics: [SearchDiagnostic] = []

    /// A run over `text`.
    init(text: String, dates: QueryDateContext) {
        self.text = text
        self.dates = dates
        let scalars = Array(text.unicodeScalars)
        var offsets: [Int] = []
        offsets.reserveCapacity(scalars.count + 1)
        var offset = 0
        for scalar in scalars {
            offsets.append(offset)
            offset += scalar.utf16.count
        }
        offsets.append(offset)
        self.scalars = scalars
        self.offsets = offsets
    }

    /// Parses the whole text.
    mutating func run() -> ParsedSearchQuery {
        while true {
            skipSpaces()
            guard index < scalars.count else {
                break
            }
            readClause()
        }
        var operatorDiagnostics: [SearchDiagnostic] = []
        let groups = assembleGroups(diagnostics: &operatorDiagnostics)
        return ParsedSearchQuery(text: text, groups: groups, diagnostics: Self.merge(diagnostics, operatorDiagnostics))
    }

    // MARK: Clauses

    /// Reads one clause, operator or ignored item starting at a non-space scalar.
    private mutating func readClause() {
        let start = index
        if isOr(at: index) {
            items.append(.or(span(start, start + 2)))
            index += 2
            return
        }
        var excluded = false
        if scalars[index] == "-" {
            if index + 1 == scalars.count || Self.isSpace(scalars[index + 1]) {
                diagnose(.loneMinus, start, start + 1)
                index += 1
                return
            }
            excluded = true
            index += 1
        }
        if Self.isQuote(scalars[index]) {
            readPhrase(start: start, excluded: excluded)
            return
        }
        let bareStart = index
        let bareEnd = scanBare(from: bareStart)
        let nameLimit = min(bareEnd, bareStart + Self.longestModifierName + 1)
        if let colon = firstColon(in: bareStart..<nameLimit), colon > bareStart {
            let name = string(bareStart..<colon)
            if let modifier = SearchModifier(name: name) {
                readModifier(modifier, start: start, excluded: excluded, colon: colon, bareEnd: bareEnd)
                return
            }
            switch QueryFolding.asciiLowercased(name) {
            case "to":
                index = bareEnd
                appendWord(start: start, excluded: excluded, unsupported: .to)
                return
            case "creator":
                index = bareEnd
                appendWord(start: start, excluded: excluded, unsupported: .creator)
                return
            default:
                break
            }
        }
        index = bareEnd
        readTerm(start: start, excluded: excluded, bare: bareStart..<bareEnd)
    }

    /// A phrase: the opening quote is at `index`.
    private mutating func readPhrase(start: Int, excluded: Bool) {
        let quoted = readQuoted(from: index)
        index = quoted.end
        if !quoted.closed {
            diagnose(.unclosedQuote, start, quoted.end)
        }
        guard !quoted.inner.isEmpty else {
            diagnose(.emptyPhrase, start, quoted.end)
            return
        }
        append(excluded: excluded, body: .phrase(string(quoted.inner)), start: start, end: quoted.end)
    }

    /// A word or a prefix spanning `bare`; `index` is already past it.
    private mutating func readTerm(start: Int, excluded: Bool, bare: Range<Int>) {
        guard scalars[bare.upperBound - 1] == "*" else {
            append(excluded: excluded, body: .word(string(bare)), start: start, end: bare.upperBound)
            return
        }
        var stemEnd = bare.upperBound
        while stemEnd > bare.lowerBound, scalars[stemEnd - 1] == "*" {
            work += 1
            stemEnd -= 1
        }
        let stem = bare.lowerBound..<stemEnd
        work += stem.count
        let isCJK = !stem.isEmpty && scalars[stem].allSatisfy { ScalarClass($0) == .cjk }
        if stem.count >= 3 || isCJK {
            append(excluded: excluded, body: .prefix(string(stem)), start: start, end: bare.upperBound)
        } else {
            diagnose(.prefixTooShort, start, bare.upperBound)
            append(excluded: excluded, body: .word(string(bare)), start: start, end: bare.upperBound)
        }
    }

    /// A modifier whose name ends at `colon`; its value is quoted or runs to `bareEnd`.
    private mutating func readModifier(_ modifier: SearchModifier, start: Int, excluded: Bool, colon: Int, bareEnd: Int) {
        let valueStart = colon + 1
        let value: String
        let quoted: Bool
        if valueStart < scalars.count, Self.isQuote(scalars[valueStart]) {
            let read = readQuoted(from: valueStart)
            index = read.end
            if !read.closed {
                diagnose(.unclosedQuote, start, read.end)
            }
            value = string(read.inner)
            quoted = true
        } else {
            index = bareEnd
            value = string(valueStart..<bareEnd)
            quoted = false
        }
        guard !value.isEmpty else {
            diagnose(.modifierWithoutValue(modifier), start, index)
            appendWord(start: start, excluded: excluded, unsupported: nil)
            return
        }
        let reading = QueryValues.filter(modifier, value: value, quoted: quoted, dates: dates)
        switch reading {
        case .filter(let filter):
            if filter.isUnreadable {
                diagnose(.unreadableValue(modifier), start, index)
            }
            append(excluded: excluded, body: .filter(filter), start: start, end: index)
        case .unsupported(let unsupported):
            appendWord(start: start, excluded: excluded, unsupported: unsupported)
        }
    }

    /// The clause from `start` (after its `-`) to `index` as a word; with `unsupported`, also its diagnostic.
    private mutating func appendWord(start: Int, excluded: Bool, unsupported: UnsupportedModifier?) {
        if let unsupported {
            diagnose(.unsupportedModifier(unsupported), start, index)
        }
        let wordStart = excluded ? start + 1 : start
        append(excluded: excluded, body: .word(string(wordStart..<index)), start: start, end: index)
    }

    /// Records a clause.
    private mutating func append(excluded: Bool, body: SearchClauseBody, start: Int, end: Int) {
        let meaning = SearchClauseMeaning(excluded: excluded, body: body)
        items.append(.clause(SearchClause(meaning: meaning, span: span(start, end))))
    }

    // MARK: Groups

    /// Joins clauses separated by `OR` into groups (Q1); an `OR` without a clause on each side is ignored, and
    /// said in `operatorDiagnostics`, in text order.
    private func assembleGroups(diagnostics operatorDiagnostics: inout [SearchDiagnostic]) -> [SearchClauseGroup] {
        var groups: [[SearchClause]] = []
        var pendingOr: QueryTextSpan?
        for item in items {
            switch item {
            case .or(let orSpan):
                if groups.isEmpty {
                    operatorDiagnostics.append(SearchDiagnostic(kind: .danglingOr, span: orSpan))
                } else if pendingOr != nil {
                    operatorDiagnostics.append(SearchDiagnostic(kind: .repeatedOr, span: orSpan))
                } else {
                    pendingOr = orSpan
                }
            case .clause(let clause):
                if pendingOr != nil, !groups.isEmpty {
                    groups[groups.count - 1].append(clause)
                } else {
                    groups.append([clause])
                }
                pendingOr = nil
            }
        }
        if let pendingOr {
            operatorDiagnostics.append(SearchDiagnostic(kind: .danglingOr, span: pendingOr))
        }
        return groups.map(SearchClauseGroup.init(clauses:))
    }

    /// Two lists in text order merged into one in text order, `first`'s entry first where both start together.
    private static func merge(_ first: [SearchDiagnostic], _ second: [SearchDiagnostic]) -> [SearchDiagnostic] {
        var merged: [SearchDiagnostic] = []
        merged.reserveCapacity(first.count + second.count)
        var left = 0
        var right = 0
        while left < first.count || right < second.count {
            if right == second.count || (left < first.count && first[left].span.start <= second[right].span.start) {
                merged.append(first[left])
                left += 1
            } else {
                merged.append(second[right])
                right += 1
            }
        }
        return merged
    }

    // MARK: Scanning

    /// Moves past white space.
    private mutating func skipSpaces() {
        while index < scalars.count, Self.isSpace(scalars[index]) {
            work += 1
            index += 1
        }
    }

    /// The end of the run of non-space scalars starting at `start`; quotes inside it are characters.
    private mutating func scanBare(from start: Int) -> Int {
        var end = start
        while end < scalars.count, !Self.isSpace(scalars[end]) {
            work += 1
            end += 1
        }
        return end
    }

    /// The first `:` in `range`.
    private mutating func firstColon(in range: Range<Int>) -> Int? {
        for position in range {
            work += 1
            if scalars[position] == ":" {
                return position
            }
        }
        return nil
    }

    /// The quoted run whose opening quote is at `quote`: its inner range trimmed of white space, the position
    /// after its closing quote (or the end of the text), and whether a closing quote was found.
    private mutating func readQuoted(from quote: Int) -> (inner: Range<Int>, end: Int, closed: Bool) {
        var close = quote + 1
        while close < scalars.count, !Self.isQuote(scalars[close]) {
            work += 1
            close += 1
        }
        let closed = close < scalars.count
        var lower = quote + 1
        var upper = close
        while lower < upper, Self.isSpace(scalars[lower]) {
            work += 1
            lower += 1
        }
        while upper > lower, Self.isSpace(scalars[upper - 1]) {
            work += 1
            upper -= 1
        }
        return (lower..<upper, closed ? close + 1 : close, closed)
    }

    /// Whether `OR` stands alone at `position`.
    private func isOr(at position: Int) -> Bool {
        position + 1 < scalars.count && scalars[position] == "O" && scalars[position + 1] == "R"
            && (position + 2 == scalars.count || Self.isSpace(scalars[position + 2]))
    }

    /// The text of `range`.
    private mutating func string(_ range: Range<Int>) -> String {
        work += range.count
        return String(String.UnicodeScalarView(scalars[range]))
    }

    /// The span from scalar `start` to scalar `end`.
    private func span(_ start: Int, _ end: Int) -> QueryTextSpan {
        QueryTextSpan(start: offsets[start], end: offsets[end])
    }

    /// Records a diagnostic over scalars `start..<end`.
    private mutating func diagnose(_ kind: SearchDiagnosticKind, _ start: Int, _ end: Int) {
        diagnostics.append(SearchDiagnostic(kind: kind, span: span(start, end)))
    }

    /// The length of the longest name a modifier or an unsupported modifier has (`mentions`), so the colon of a
    /// modifier is never sought further into a word.
    static let longestModifierName = 8

    /// Unicode white space separates clauses (2.1).
    static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace
    }

    /// The quote characters: `"`, and the curly and low quotes text substitution may type.
    static func isQuote(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x22, 0x201C, 0x201D, 0x201E: true
        default: false
        }
    }
}
