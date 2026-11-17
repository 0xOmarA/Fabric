internal import FabricJSON
internal import Foundation

/// One problem of a theme file, by its line.
nonisolated package struct ThemeProblem: Sendable, Equatable, CustomStringConvertible {
    /// The line, from 1.
    package let line: Int
    /// What is wrong, in a sentence.
    package let message: String

    /// A problem of its parts.
    package init(line: Int, message: String) {
        self.line = line
        self.message = message
    }

    /// "line 4: …".
    package var description: String {
        "line \(line): \(message)"
    }
}

/// What reading a theme file found: the theme, when the file is one, and every problem, each by its line.
nonisolated package struct ThemeFileReading: Sendable, Equatable {
    /// The theme; nil when any problem was found.
    package let theme: ImportedTheme?
    /// The problems, in the order of the file.
    package let problems: [ThemeProblem]
    /// The line each role of each palette is on, for the contrast check's messages.
    package let lines: [ThemeAppearance: [String: Int]]
}

/// Reads a theme file (DESIGN.md 2.7.6). Every problem is found and named by line, never only the first: an unknown
/// key or role, a role that is Fabric's own (with why), a colour not written `#RRGGBB` or `#RRGGBBAA`, a value of the
/// wrong type, a key written twice, a `$schema` or version this Fabric does not read, a name that is empty, too long or
/// holds a control character. A file over `maximumBytes` is refused before it is parsed; the format has no nesting
/// beyond its two palettes, so a deeply nested value is a value of the wrong type.
nonisolated package enum ThemeFile {
    /// The largest file read: far above the roughly 15 KB of a theme that sets every role in both palettes.
    package static let maximumBytes = 64 * 1024
    /// The longest name or author, in characters.
    package static let maximumNameLength = 60

    /// The keys a theme file has.
    private static let keys: Set<String> = ["$schema", "version", "name", "author", "light", "dark", "adjusted"]

    /// Reads `bytes`.
    package static func read(_ bytes: [UInt8]) -> ThemeFileReading {
        guard bytes.count <= maximumBytes else {
            return refusal(line: 1, "the file is larger than 64 KB, which no theme needs")
        }
        let document: JSONDocument
        do {
            document = try JSONDocument.parse(bytes)
        } catch {
            return refusal(line: line(of: error.offset ?? 0, in: bytes), "this is not a JSON document")
        }
        var reader = Reader(bytes: bytes)
        let theme = reader.read(document.root)
        let problems = reader.problems.enumerated().sorted { ($0.element.line, $0.offset) < ($1.element.line, $1.offset) }.map(\.element)
        return ThemeFileReading(theme: problems.isEmpty ? theme : nil, problems: problems, lines: reader.lines)
    }

    /// A reading with one problem and no theme.
    private static func refusal(line: Int, _ message: String) -> ThemeFileReading {
        ThemeFileReading(theme: nil, problems: [ThemeProblem(line: line, message: message)], lines: [:])
    }

    /// The line of byte `offset`, from 1.
    static func line(of offset: Int, in bytes: [UInt8]) -> Int {
        bytes.prefix(max(0, min(offset, bytes.count))).reduce(1) { lines, byte in byte == UInt8(ascii: "\n") ? lines + 1 : lines }
    }

    /// One pass over a document, gathering problems as it goes.
    private struct Reader {
        /// The file.
        let bytes: [UInt8]
        /// The problems found so far.
        var problems: [ThemeProblem] = []
        /// Each palette's roles by line.
        var lines: [ThemeAppearance: [String: Int]] = [:]

        /// The theme `root` describes, as far as it can be read.
        mutating func read(_ root: JSONView) -> ImportedTheme? {
            guard root.kind == .object, let members = try? root.members() else {
                problem(root, "a theme file is one JSON object")
                return nil
            }
            unique(root, "the file")
            for member in members where !ThemeFile.keys.contains(member.key.rawValue) {
                problem(member.value, "“\(member.key.rawValue)” is not part of a theme file")
            }
            let fields = Dictionary(members.map { ($0.key.rawValue, $0.value) }, uniquingKeysWith: { first, _ in first })
            if let schema = fields["$schema"] {
                if (try? schema.string()) != ImportedTheme.schemaIdentifier {
                    problem(schema, "“$schema” must be “\(ImportedTheme.schemaIdentifier)”")
                }
            } else {
                problem(root, "the file has no “$schema”; a theme file names “\(ImportedTheme.schemaIdentifier)”")
            }
            if let version = fields["version"] {
                if (try? version.int64()) != Int64(ImportedTheme.version) {
                    problem(version, "this Fabric reads version \(ImportedTheme.version) of the theme file")
                }
            } else {
                problem(root, "the file has no “version”")
            }
            let name = text(fields["name"], "name", required: true, at: root)
            let author = text(fields["author"], "author", required: false, at: root)
            var palettes: [ThemeAppearance: ThemePalette] = [:]
            for appearance in ThemeAppearance.allCases {
                if let view = fields[appearance.rawValue], let palette = palette(view, appearance) {
                    palettes[appearance] = palette
                }
            }
            if fields["light"] == nil && fields["dark"] == nil {
                problem(root, "a theme gives a “light” palette, a “dark” palette or both")
            }
            var adjustments: [ThemeAdjustment] = []
            if let adjusted = fields["adjusted"] {
                adjustments = self.adjustments(adjusted)
            }
            guard let name else {
                return nil
            }
            return ImportedTheme(name: name, author: author, palettes: palettes, adjustments: adjustments)
        }

        /// A palette's colours, each role checked.
        mutating func palette(_ view: JSONView, _ appearance: ThemeAppearance) -> ThemePalette? {
            guard view.kind == .object, let members = try? view.members() else {
                problem(view, "“\(appearance.rawValue)” must be an object of role names and colours")
                return nil
            }
            unique(view, "“\(appearance.rawValue)”")
            if members.isEmpty {
                problem(view, "“\(appearance.rawValue)” sets no colour")
            }
            var colours: [String: SRGBValue] = [:]
            for member in members {
                let role = member.key.rawValue
                lines[appearance, default: [:]][role] = ThemeFile.line(of: member.value.byteOffset, in: bytes)
                switch ThemeRoleCatalog.status(of: role) {
                case .unknown:
                    problem(member.value, "there is no colour role named “\(role)”")
                case .fabricsOwn(let own):
                    problem(member.value, "“\(role)” is Fabric's own colour: \(own.reason)")
                case .settable:
                    guard member.value.kind == .string, let text = try? member.value.string(), let colour = ThemeColourText.colour(text) else {
                        problem(member.value, "“\(role)” must be a colour written #RRGGBB or #RRGGBBAA")
                        continue
                    }
                    colours[role] = colour
                }
            }
            return ThemePalette(colours)
        }

        /// The adjustments the file records.
        mutating func adjustments(_ view: JSONView) -> [ThemeAdjustment] {
            guard view.kind == .array, let elements = try? view.elements() else {
                problem(view, "“adjusted” must be a list")
                return []
            }
            var adjustments: [ThemeAdjustment] = []
            for element in elements {
                guard element.kind == .object, let palette = try? element.decode(String.self, at: "palette"),
                    let appearance = ThemeAppearance(rawValue: palette), let role = try? element.decode(String.self, at: "role"),
                    let from = (try? element.decode(String.self, at: "from")).flatMap(ThemeColourText.colour), (try? element.members().count) == 3
                else {
                    problem(element, "each entry of “adjusted” names its “palette”, its “role” and the colour it came “from”")
                    continue
                }
                adjustments.append(ThemeAdjustment(appearance: appearance, role: role, from: from))
            }
            return adjustments
        }

        /// The text of a name or author: present when required, a string, not empty, not too long, no control
        /// characters.
        mutating func text(_ view: JSONView?, _ key: String, required: Bool, at root: JSONView) -> String? {
            guard let view else {
                if required {
                    problem(root, "the file has no “\(key)”")
                }
                return nil
            }
            guard view.kind == .string, let text = try? view.string() else {
                problem(view, "“\(key)” must be text")
                return nil
            }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.count <= ThemeFile.maximumNameLength, !trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
            else {
                problem(view, "“\(key)” must be 1 to \(ThemeFile.maximumNameLength) characters on one line")
                return nil
            }
            return trimmed
        }

        /// A problem when `view` writes a key twice.
        mutating func unique(_ view: JSONView, _ what: String) {
            if (try? view.keyUniqueness()) == .duplicated {
                problem(view, "\(what) writes a key twice")
            }
        }

        /// Records a problem at `view`'s line.
        mutating func problem(_ view: JSONView, _ message: String) {
            problems.append(ThemeProblem(line: ThemeFile.line(of: view.byteOffset, in: bytes), message: message))
        }
    }
}

/// The byte offset a grammar error names.
private extension JSONParseError {
    /// The offset, when the error has one.
    var offset: Int? {
        switch self {
        case .unexpectedEnd(let offset), .unexpectedByte(_, let offset), .invalidEscape(let offset), .trailingContent(let offset), .unreadable(let offset):
            offset
        case .documentTooLarge:
            nil
        }
    }
}
