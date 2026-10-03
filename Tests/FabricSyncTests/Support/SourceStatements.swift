import Foundation

/// Every SQL text the Swift sources under `Sources/` declare, read the way lint L11 reads them (DC 2.2).
///
/// Statements are private to their targets, so no test target can enumerate them through types. The scan
/// reads each file with a small lexer that skips comments and understands Swift string literals, then
/// collects three shapes: the string literals inside every `var sql: StaticString { ... }` body (one
/// statement each, switch cases included), the heat its enclosing type declares in
/// `var heat: StatementHeat { ... }`, and the literals of every `: [StaticString] = [ ... ]` declaration (the
/// creation DDL of schema modules). A type whose heat body names both `.hot` and `.ordinary` is reported,
/// because the scan cannot tell which case is hot; such a type is split into one hot and one ordinary enum.
struct SourceStatements {
    /// Every statement, in file order.
    let statements: [SourceStatement]
    /// Every creation DDL statement, in file order.
    let definitions: [SourceDefinition]
    /// The number of `var sql: StaticString` bodies found.
    let sqlBodies: Int
    /// Types whose heat names both cases, as `file: type scope`.
    let mixedHeat: [String]
    /// Files with a `var sql` body that holds no literal (a protocol requirement, or a body the lexer misread).
    let emptySQLBodies: [String]

    /// Scans every `.swift` file under `root/Sources`.
    static func scan(root: URL) throws -> SourceStatements {
        let sources = root.appending(path: "Sources")
        guard let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            throw SourceScanError.unreadable(sources.path(percentEncoded: false))
        }
        let files = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            .sorted { $0.path(percentEncoded: false) < $1.path(percentEncoded: false) }
        let scans = try files.map { file in
            let relative = String(file.path(percentEncoded: false).dropFirst(root.path(percentEncoded: false).count))
            return FileScan(file: relative, tokens: SourceLexer.tokens(of: try String(contentsOf: file, encoding: .utf8)))
        }
        return SourceStatements(
            statements: scans.flatMap(\.statements), definitions: scans.flatMap(\.definitions),
            sqlBodies: scans.map(\.sqlBodies).reduce(0, +), mixedHeat: scans.flatMap(\.mixedHeat),
            emptySQLBodies: scans.filter { $0.emptySQLBodies > 0 }.map(\.file))
    }
}

/// One statement found in a source file.
struct SourceStatement: Hashable {
    /// The file, relative to the repository root.
    let file: String
    /// The SQL text.
    let sql: String
    /// The heat its type declares.
    let heat: SourceHeat
}

/// One creation DDL statement found in a source file.
struct SourceDefinition: Hashable {
    /// The file, relative to the repository root.
    let file: String
    /// The DDL text.
    let sql: String
}

/// The heat a statement type declares.
enum SourceHeat: Hashable {
    /// `var heat: StatementHeat { .hot }`.
    case hot
    /// No heat declaration, or `.ordinary`.
    case ordinary
}

/// Why the scan could not run.
enum SourceScanError: Error {
    /// The folder could not be listed.
    case unreadable(String)
}

/// The statements, definitions and heat of one file.
private struct FileScan {
    /// The file, relative to the repository root.
    let file: String
    /// The statements.
    let statements: [SourceStatement]
    /// The creation DDL.
    let definitions: [SourceDefinition]
    /// The number of `var sql` bodies.
    let sqlBodies: Int
    /// Mixed-heat types.
    let mixedHeat: [String]
    /// The number of `var sql` bodies without a literal.
    let emptySQLBodies: Int

    /// Parses the tokens of `file`.
    init(file: String, tokens: [SourceToken]) {
        self.file = file
        var parser = TokenParser(tokens: tokens)
        parser.run()
        let heats = parser.heatWords.mapValues { words -> HeatDeclaration in
            switch (words.contains("hot"), words.contains("ordinary")) {
            case (true, true): .mixed
            case (true, false): .hot
            case (false, _): .ordinary
            }
        }
        statements = parser.sqlBodies.flatMap { body in
            let heat: SourceHeat = heats[body.scope] == .hot ? .hot : .ordinary
            return body.literals.map { SourceStatement(file: file, sql: $0, heat: heat) }
        }
        definitions = parser.definitions.map { SourceDefinition(file: file, sql: $0) }
        sqlBodies = parser.sqlBodies.count
        emptySQLBodies = parser.sqlBodies.filter(\.literals.isEmpty).count
        mixedHeat = heats.filter { $0.value == .mixed }.keys.sorted().map { "\(file): type scope \($0)" }
    }
}

/// What a type's heat body names.
private enum HeatDeclaration: Equatable {
    /// Only `.hot`.
    case hot
    /// Only `.ordinary`, or nothing.
    case ordinary
    /// Both: the scan cannot attribute heat per case.
    case mixed
}

/// The literals of one `var sql` body and the type scope that declares it.
private struct SQLBody {
    /// The innermost enclosing type scope.
    let scope: Int
    /// The string literals, one statement each.
    let literals: [String]
}

/// Walks the tokens of one file, tracking type scopes.
private struct TokenParser {
    /// The tokens.
    let tokens: [SourceToken]
    /// The `var sql` bodies found.
    private(set) var sqlBodies: [SQLBody] = []
    /// The words of each type scope's heat body.
    private(set) var heatWords: [Int: Set<String>] = [:]
    /// The creation DDL literals found.
    private(set) var definitions: [String] = []
    /// Open braces: the type scope number for a type body, `nil` for any other block.
    private var scopes: [Int?] = []
    /// The next type scope number.
    private var nextScope = 0
    /// The index of the token after the last brace or semicolon.
    private var statementStart = 0
    /// The current token.
    private var index = 0

    /// A parser over `tokens`.
    init(tokens: [SourceToken]) {
        self.tokens = tokens
    }

    /// Parses every token.
    mutating func run() {
        while index < tokens.count {
            if matches(Self.sqlBody) {
                index += Self.sqlBody.count
                sqlBodies.append(SQLBody(scope: currentTypeScope, literals: collect(closing: "}").strings))
            } else if matches(Self.heatBody) {
                index += Self.heatBody.count
                heatWords[currentTypeScope, default: []].formUnion(collect(closing: "}").words)
            } else if matches(Self.definitionList) {
                index += Self.definitionList.count
                definitions.append(contentsOf: collect(closing: "]").strings)
            } else {
                step()
            }
        }
    }

    /// `var sql: StaticString {`.
    private static let sqlBody: [SourceToken] = [
        .word("var"), .word("sql"), .punct(":"), .word("StaticString"), .punct("{"),
    ]
    /// `var heat: StatementHeat {`.
    private static let heatBody: [SourceToken] = [
        .word("var"), .word("heat"), .punct(":"), .word("StatementHeat"), .punct("{"),
    ]
    /// `: [StaticString] = [`.
    private static let definitionList: [SourceToken] = [
        .punct(":"), .punct("["), .word("StaticString"), .punct("]"), .punct("="), .punct("["),
    ]
    /// Keywords that open a type body.
    private static let typeKeywords: Set<String> = ["enum", "struct", "class", "actor", "extension", "protocol"]

    /// The innermost open type scope, or -1 at file level.
    private var currentTypeScope: Int {
        scopes.reversed().compactMap(\.self).first ?? -1
    }

    /// Whether `pattern` starts at the current token.
    private func matches(_ pattern: [SourceToken]) -> Bool {
        tokens[index...].starts(with: pattern)
    }

    /// Consumes one token, tracking braces.
    private mutating func step() {
        switch tokens[index] {
        case .punct("{"):
            let opensType = tokens[statementStart..<index].contains { token in
                if case .word(let word) = token { Self.typeKeywords.contains(word) } else { false }
            }
            scopes.append(opensType ? nextScope : nil)
            nextScope += opensType ? 1 : 0
            statementStart = index + 1
        case .punct("}"):
            _ = scopes.popLast()
            statementStart = index + 1
        case .punct(";"):
            statementStart = index + 1
        case .punct, .word, .string:
            break
        }
        index += 1
    }

    /// Consumes tokens up to the bracket that closes the one just consumed, returning the strings and words
    /// inside.
    private mutating func collect(closing: Character) -> Collected {
        let opening: Character = closing == "}" ? "{" : "["
        var depth = 1
        var collected = Collected()
        while index < tokens.count, depth > 0 {
            switch tokens[index] {
            case .punct(opening): depth += 1
            case .punct(closing): depth -= 1
            case .string(let text): collected.strings.append(text)
            case .word(let word): collected.words.insert(word)
            case .punct: break
            }
            index += 1
        }
        statementStart = index
        return collected
    }
}

/// The strings and words inside one bracketed body.
private struct Collected {
    /// String literals in order.
    var strings: [String] = []
    /// Identifier words.
    var words: Set<String> = []
}
