import Foundation
import Testing

/// Checks component ownership, live callers and direct drawing or binding bypasses.
struct ComponentInventoryTests {
    /// A catalogue entry shared with lint L52.
    private struct Component: Decodable {
        /// The diagnostic and catalogue name.
        let name: String
        /// The only files allowed to draw or bind this component directly.
        let owners: Set<String>
        /// Swift expressions at component entry points.
        let call: String
        /// Swift expressions that bypass the component.
        let bypass: String
    }

    /// Duplicate or missing owners, an unused component, and a local bypass must fail the inventory. Each pattern runs
    /// only on the files that hold one of the words every match of it contains (`SourceIndex`), and the search for an
    /// outside caller stops at the first, since only whether there is one matters: running every pattern over every
    /// file took four minutes and starved at load.
    @Test func cataloguedComponentsHaveOneOwnerAndLiveCallers() throws {
        // Arrange
        let root = GeneratedPictureInventoryTests.root
        let data = try Data(contentsOf: root.appendingPathComponent("docs/design/component-inventory.json"))
        let catalogue = try JSONDecoder().decode([Component].self, from: data)
        let sources = try GeneratedPictureInventoryTests.pictureSources(preservingWhitespace: true)

        // Act
        let names = catalogue.map(\.name)
        let paths = Set(sources.keys.map { "Sources/" + $0 })
        let index = try SourceIndex(sources.map { ("Sources/" + $0.key, $0.value) })
        let discrepancies = try catalogue.flatMap { component in
            let call = try NSRegularExpression(pattern: component.call)
            let bypass = try NSRegularExpression(pattern: component.bypass)
            var violations: [String] = []
            let callers = index.files(mayMatch: component.call).subtracting(component.owners)
            let externalCalls = callers.contains { index.matches(call, in: $0) } ? 1 : 0
            for path in index.files(mayMatch: component.bypass).subtracting(component.owners).sorted() where index.matches(bypass, in: path) {
                violations.append("\(component.name) bypass in \(path)")
            }
            if component.owners.isEmpty {
                violations.append("\(component.name) has no owner files")
            }
            violations += component.owners.subtracting(paths).map { "\(component.name) owner missing at \($0)" }
            if externalCalls == 0 {
                violations.append("\(component.name) has no caller outside its owner files")
            }
            return violations.sorted()
        }

        // Assert
        #expect(names.contains("PersonPicture"))
        #expect(Set(names).count == names.count, "A component must have one inventory entry for its owner files")
        #expect(discrepancies.isEmpty, "\(discrepancies.joined(separator: "\n"))")
    }
}

/// The sources with an index of the identifiers they hold, so a pattern runs only where it can match. Every literal a
/// pattern requires (`InventoryLiterals.required`) is made of identifier characters, so a file contains it only inside
/// one of its identifier tokens: the tokens holding the literal are found in one string of all tokens, and their files
/// are the candidates.
private final class SourceIndex {
    /// Each file's text, by path.
    private let texts: [String: String]
    /// Every distinct identifier token, in the order of `joined`.
    private let tokens: [String]
    /// Each token's start in `joined`, in UTF-16 units.
    private let starts: [Int]
    /// All tokens, one per line.
    private let joined: NSString
    /// The files that hold each token.
    private let filesByToken: [String: [String]]
    /// The candidates already worked out, by literal.
    private var cache: [String: Set<String>] = [:]

    /// The index of `files`, each a path and its text.
    init(_ files: [(String, String)]) throws {
        let identifier = try NSRegularExpression(pattern: "[A-Za-z_][A-Za-z0-9_]*")
        var filesByToken: [String: [String]] = [:]
        for (path, text) in files {
            let ns = text as NSString
            var seen = Set<String>()
            for match in identifier.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                seen.insert(ns.substring(with: match.range))
            }
            for token in seen {
                filesByToken[token, default: []].append(path)
            }
        }
        let tokens = filesByToken.keys.sorted()
        var starts: [Int] = []
        var offset = 0
        for token in tokens {
            starts.append(offset)
            offset += (token as NSString).length + 1
        }
        texts = Dictionary(uniqueKeysWithValues: files)
        self.tokens = tokens
        self.starts = starts
        joined = tokens.joined(separator: "\n") as NSString
        self.filesByToken = filesByToken
    }

    /// The files a match of `pattern` could be in: those holding one of its required literals, or every file when it
    /// requires none.
    func files(mayMatch pattern: String) -> Set<String> {
        guard let words = InventoryLiterals.required(in: pattern) else {
            return Set(texts.keys)
        }
        return words.reduce(into: Set<String>()) { files, word in
            files.formUnion(self.files(holding: word))
        }
    }

    /// Whether `regex` matches the file at `path`.
    func matches(_ regex: NSRegularExpression, in path: String) -> Bool {
        guard let text = texts[path] else {
            return false
        }
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// The files whose text holds `word`.
    private func files(holding word: String) -> Set<String> {
        if let known = cache[word] {
            return known
        }
        var found = Set<String>()
        var from = 0
        while from < joined.length {
            let hit = joined.range(of: word, options: .literal, range: NSRange(location: from, length: joined.length - from))
            guard hit.location != NSNotFound else {
                break
            }
            let index = token(at: hit.location)
            found.formUnion(filesByToken[tokens[index]] ?? [])
            from = index + 1 < starts.count ? starts[index + 1] : joined.length
        }
        cache[word] = found
        return found
    }

    /// The index of the token that holds position `location` of `joined`: the last whose start is not after it.
    private func token(at location: Int) -> Int {
        var low = 0
        var high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= location {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return low
    }
}

/// The literals every match of a catalogue pattern contains, read from the pattern's own syntax: one of a set of
/// identifier runs that no match can leave out (an alternation needs one of each branch's, a sequence one of any of its
/// required parts; optional parts, lookarounds, classes and escapes require nothing).
enum InventoryLiterals {
    /// The literals, at least one of which is in every match of `pattern`; nil when the pattern guarantees none.
    static func required(in pattern: String) -> Set<String>? {
        var parser = Parser(characters: Array(pattern))
        let found = parser.alternation()
        return parser.position == parser.characters.count ? found : nil
    }

    /// A reader of one pattern.
    private struct Parser {
        /// The pattern.
        let characters: [Character]
        /// Where reading stands.
        var position = 0

        /// Branches separated by `|`: one literal of each branch.
        mutating func alternation() -> Set<String>? {
            var branches = [sequence()]
            while position < characters.count, characters[position] == "|" {
                position += 1
                branches.append(sequence())
            }
            var union = Set<String>()
            for branch in branches {
                guard let branch else {
                    return nil
                }
                union.formUnion(branch)
            }
            return union
        }

        /// Consumes a quantifier after an atom; true when it allows the atom to be absent.
        mutating func optionalQuantifier() -> Bool? {
            guard position < characters.count else {
                return nil
            }
            switch characters[position] {
            case "?", "*":
                position += 1
                skipLazyOrPossessive()
                return true
            case "+":
                position += 1
                skipLazyOrPossessive()
                return false
            case "{":
                guard let end = characters[position...].firstIndex(of: "}") else {
                    return nil
                }
                let low = String(characters[(position + 1)..<end]).split(separator: ",", omittingEmptySubsequences: false).first ?? ""
                position = end + 1
                skipLazyOrPossessive()
                return low.trimmingCharacters(in: .whitespaces).isEmpty || low.trimmingCharacters(in: .whitespaces) == "0"
            default:
                return nil
            }
        }

        /// Skips a `?` or `+` that makes the last quantifier lazy or possessive.
        mutating func skipLazyOrPossessive() {
            if position < characters.count, characters[position] == "?" || characters[position] == "+" {
                position += 1
            }
        }

        /// A sequence up to `|` or `)`: the longest required literal set among its parts.
        mutating func sequence() -> Set<String>? {
            var best: Set<String>?
            var run = ""
            func shortest(_ set: Set<String>) -> Int {
                set.map(\.count).min() ?? 0
            }
            func closeRun() {
                if !run.isEmpty, best.map({ run.count > shortest($0) }) ?? true {
                    best = [run]
                }
                run = ""
            }
            while position < characters.count, characters[position] != "|", characters[position] != ")" {
                let character = characters[position]
                if character == "(" {
                    closeRun()
                    position += 1
                    var look = false
                    if characters[position...].starts(with: Array("?:")) {
                        position += 2
                    } else if characters[position...].starts(with: Array("?<=")) || characters[position...].starts(with: Array("?<!")) {
                        look = true
                        position += 3
                    } else if characters[position...].starts(with: Array("?=")) || characters[position...].starts(with: Array("?!")) {
                        look = true
                        position += 2
                    }
                    let inner = alternation()
                    guard position < characters.count, characters[position] == ")" else {
                        return nil
                    }
                    position += 1
                    let optional = optionalQuantifier() ?? false
                    if !look, !optional, let inner, best.map({ shortest(inner) > shortest($0) }) ?? true {
                        best = inner
                    }
                } else if character == "[" {
                    closeRun()
                    position += 1
                    if position < characters.count, characters[position] == "^" { position += 1 }
                    if position < characters.count, characters[position] == "]" { position += 1 }
                    while position < characters.count, characters[position] != "]" {
                        position += characters[position] == "\\" ? 2 : 1
                    }
                    position += 1
                    _ = optionalQuantifier()
                } else if character == "\\" {
                    closeRun()
                    position += 2
                    _ = optionalQuantifier()
                } else if character.isASCII, character.isLetter || character.isNumber || character == "_" {
                    position += 1
                    switch optionalQuantifier() {
                    case true?:
                        closeRun()
                    case false?:
                        run.append(character)
                        closeRun()
                    case nil:
                        run.append(character)
                    }
                } else {
                    closeRun()
                    position += 1
                    _ = optionalQuantifier()
                }
            }
            closeRun()
            return best
        }
    }
}

