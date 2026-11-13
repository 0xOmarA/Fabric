import Foundation

/// The two parser conformance corpora checked in under `Fixtures` (their `SOURCE.md` files say where each comes from):
/// html5lib-tests' tokenizer tests and web-platform-tests' tree construction tests.
enum ConformanceCorpus {
    /// The folder of the corpora.
    static let fixtures = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Fixtures", directoryHint: .isDirectory)

    /// The tokenizer tests' folder.
    static let tokenizerFolder = fixtures.appending(path: "html5lib-tokenizer", directoryHint: .isDirectory)

    /// The tree construction tests' folder.
    static let treeFolder = fixtures.appending(path: "wpt-tree-construction", directoryHint: .isDirectory)

    /// The known outcome of every case that is not an exact match, one line per case.
    static let expectations = fixtures.appending(path: "parser-conformance-expectations.txt")

    /// The files of `folder` with `suffix`, sorted by name.
    static func files(in folder: URL, suffix: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(suffix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The SHA-256 lines of a `SOURCE.md`, file name to digest.
    static func pinnedDigests(in folder: URL) throws -> [String: String] {
        let text = try String(contentsOf: folder.appending(path: "SOURCE.md"), encoding: .utf8)
        return Dictionary(
            uniqueKeysWithValues: text.split(separator: "\n").compactMap { line -> (String, String)? in
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count == 2, parts[0].count == 64 else { return nil }
                return (String(parts[1]), String(parts[0]))
            })
    }
}

/// A token as the conformance comparison sees it: comments and doctypes are not tokens Fabric keeps, text is merged.
enum ConformanceToken: Hashable, CustomStringConvertible {
    /// A start tag with its attributes, the first of duplicate names kept.
    case startTag(String, [String: String])
    /// An end tag.
    case endTag(String)
    /// Text.
    case text(String)

    var description: String {
        switch self {
        case .startTag(let name, let attributes):
            "<\(name)\(attributes.sorted { $0.key < $1.key }.map { " \($0.key)=\"\($0.value)\"" }.joined())>"
        case .endTag(let name): "</\(name)>"
        case .text(let text): "\"\(text)\""
        }
    }

    /// `tokens` with adjacent text merged and empty text removed.
    static func merged(_ tokens: [ConformanceToken]) -> [ConformanceToken] {
        tokens.reduce(into: []) { result, token in
            switch (token, result.last) {
            case (.text(let text), _) where text.isEmpty:
                break
            case (.text(let text), .text(let previous)?):
                result[result.count - 1] = .text(previous + text)
            default:
                result.append(token)
            }
        }
    }
}

/// One case of html5lib-tests' tokenizer corpus.
struct TokenizerCase: Sendable {
    /// `file#index`, the index counting from zero in the file's `tests` array.
    let id: String
    /// The case's own description.
    let description: String
    /// The input, or nil when it holds a lone surrogate, which a Swift string cannot.
    let input: String?
    /// The expected tokens normalised, or nil when they hold a lone surrogate.
    let expected: [ConformanceToken]?
    /// The tokenizer states the case starts in; empty means the data state.
    let initialStates: [String]

    /// Every case of `file`.
    static func cases(in file: URL) throws -> [TokenizerCase] {
        let data = try Data(contentsOf: file)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConformanceCorpusError.malformed(file.lastPathComponent)
        }
        // `xmlViolation.test` holds `xmlViolationTests`, for tokenizers that coerce their output to XML; not a case here.
        guard let tests = root["tests"] as? [[String: Any]] else { return [] }
        return tests.enumerated().map { index, test in
            let escaped = test["doubleEscaped"] as? Bool ?? false
            let text = { (value: Any?) -> String? in
                guard let string = value as? String else { return nil }
                return escaped ? unescaped(string) : string
            }
            return TokenizerCase(
                id: "\(file.lastPathComponent)#\(index)",
                description: test["description"] as? String ?? "",
                input: text(test["input"]),
                expected: expectedTokens(test["output"] as? [[Any]] ?? [], text: text),
                initialStates: test["initialStates"] as? [String] ?? [])
        }
    }

    /// The normalised tokens of an `output` array: comments and doctypes dropped, NUL dropped from text as the tree
    /// builder drops it in body content, text merged; nil when a string is not representable.
    private static func expectedTokens(_ output: [[Any]], text: (Any?) -> String?) -> [ConformanceToken]? {
        var tokens: [ConformanceToken] = []
        for item in output {
            switch item.first as? String {
            case "StartTag":
                guard let name = text(item[1]) else { return nil }
                var attributes: [String: String] = [:]
                for (key, value) in item.count > 2 ? (item[2] as? [String: Any] ?? [:]) : [:] {
                    guard let attributeName = text(key), let attributeValue = text(value) else { return nil }
                    attributes[attributeName] = attributeValue
                }
                tokens.append(.startTag(name, attributes))
            case "EndTag":
                guard let name = text(item[1]) else { return nil }
                tokens.append(.endTag(name))
            case "Character":
                guard let data = text(item[1]) else { return nil }
                tokens.append(.text(data.replacingOccurrences(of: "\u{0}", with: "")))
            default:
                continue
            }
        }
        return ConformanceToken.merged(tokens)
    }

    /// `text` with its `\uXXXX` escapes decoded, or nil when they spell a lone surrogate.
    private static func unescaped(_ text: String) -> String? {
        var units: [UInt16] = []
        var rest = text.utf16[...]
        while let unit = rest.popFirst() {
            if unit == 0x5C, rest.first == 0x75, rest.count >= 5,
                let value = UInt16(String(decoding: Array(rest.dropFirst().prefix(4)), as: UTF16.self), radix: 16)
            {
                units.append(value)
                rest = rest.dropFirst(5)
            } else {
                units.append(unit)
            }
        }
        return String(validating: units, as: UTF16.self)
    }
}

/// One case of the tree construction corpus.
struct TreeCase: Sendable {
    /// `file#index`, the index counting from zero in the file.
    let id: String
    /// The input.
    let data: String
    /// The context element of a fragment case, nil for a document case.
    let fragmentContext: String?
    /// Whether the case is only for the scripting flag disabled.
    let scriptingOffOnly: Bool
    /// The expected tree.
    let document: [RawNode]

    /// Whether the expected document is a frameset document: an `html` element holding a `frameset`.
    var isFramesetDocument: Bool {
        guard fragmentContext == nil else { return false }
        return document.contains { node in
            guard case .element(_, "html", _, let children) = node else { return false }
            return children.contains { child in
                guard case .element(_, "frameset", _, _) = child else { return false }
                return true
            }
        }
    }

    /// Every case of `file`.
    static func cases(in file: URL) throws -> [TreeCase] {
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        var cases: [TreeCase] = []
        var sections: [String: [String]] = [:]
        var section = ""
        var scriptingOff = false
        func finish() {
            guard let data = sections["#data"], let document = sections["#document"] else { return }
            cases.append(
                TreeCase(
                    id: "\(file.lastPathComponent)#\(cases.count)", data: data.joined(separator: "\n"),
                    fragmentContext: sections["#document-fragment"]?.first,
                    scriptingOffOnly: scriptingOff, document: RawNode.parse(dump: document)))
            sections = [:]
            scriptingOff = false
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            switch line {
            case "#data", "#description":
                if sections["#document"] != nil {
                    finish()
                }
                section = line
                sections[line] = []
            case "#errors", "#new-errors", "#document-fragment", "#script-on", "#document":
                section = line
                sections[line] = sections[line] ?? []
            case "#script-off":
                section = line
                scriptingOff = true
            default:
                sections[section, default: []].append(line)
            }
        }
        finish()
        return cases
    }
}

/// A node of a tree construction case's expected dump.
indirect enum RawNode: Sendable, Equatable {
    /// An element: its namespace prefix (`svg`, `math`) or nil for HTML, its name, attributes and children.
    case element(namespace: String?, name: String, attributes: [String: String], children: [RawNode])
    /// Text.
    case text(String)
    /// A comment, a doctype or a processing instruction.
    case other
    /// A template's contents.
    case templateContents([RawNode])

    /// The nodes of a `#document` dump: one `| `-prefixed line per node, two spaces of indent per level, text
    /// continuing over the following lines that lack the prefix.
    static func parse(dump lines: [String]) -> [RawNode] {
        var entries: [(depth: Int, content: String)] = []
        let lines = lines.reversed().drop { $0.isEmpty }.reversed()
        for line in lines {
            if line.hasPrefix("| ") {
                let body = line.dropFirst(2)
                let indent = body.prefix { $0 == " " }.count
                entries.append((indent / 2, String(body.dropFirst(indent))))
            } else if !entries.isEmpty {
                entries[entries.count - 1].content += "\n" + line
            }
        }
        var index = 0
        return nodes(at: 0, from: entries, index: &index)
    }

    /// The nodes at `depth` starting at `index`, with their descendants.
    private static func nodes(at depth: Int, from entries: [(depth: Int, content: String)], index: inout Int) -> [RawNode] {
        var result: [RawNode] = []
        while index < entries.count, entries[index].depth == depth {
            let content = entries[index].content
            index += 1
            if content.hasPrefix("\"") {
                result.append(.text(String(content.dropFirst().dropLast())))
            } else if content.hasPrefix("<!") || content.hasPrefix("<?") {
                result.append(.other)
            } else if content == "content" {
                result.append(.templateContents(nodes(at: depth + 1, from: entries, index: &index)))
            } else if content.hasPrefix("<"), content.hasSuffix(">") {
                let tag = content.dropFirst().dropLast()
                let parts = tag.split(separator: " ", maxSplits: 1)
                let namespace = parts.count == 2 ? String(parts[0]) : nil
                let name = String(parts.count == 2 ? parts[1] : tag)
                var attributes: [String: String] = [:]
                while index < entries.count, entries[index].depth == depth + 1, let attribute = attribute(entries[index].content) {
                    attributes[attribute.name] = attribute.value
                    index += 1
                }
                let children = nodes(at: depth + 1, from: entries, index: &index)
                result.append(.element(namespace: namespace, name: name, attributes: attributes, children: children))
            }
        }
        return result
    }

    /// The name and value of an attribute line `name="value"`, nil for any other line.
    private static func attribute(_ content: String) -> (name: String, value: String)? {
        guard !content.hasPrefix("\""), !content.hasPrefix("<"), content != "content",
            let separator = content.range(of: "=\""), content.hasSuffix("\"")
        else { return nil }
        return (String(content[..<separator.lowerBound]), String(content[separator.upperBound...].dropLast()))
    }
}

/// A corpus file that is not in its expected shape.
enum ConformanceCorpusError: Error {
    /// The named file could not be read as its format.
    case malformed(String)
}
