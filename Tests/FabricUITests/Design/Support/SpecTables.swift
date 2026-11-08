import Foundation

/// The tables of `docs/design/DESIGN.md`, read from the repository, so the token tests compare Fabric's tokens with
/// the spec itself rather than with a second copy of it.
enum SpecTables {
    /// The repository root, from this file's location (`Tests/FabricUITests/Design/Support/`).
    static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The spec's text, read once per process: revision 3's `docs/design/DESIGN.md`, which W14.16's tokens follow
    /// (CR-W14-38 pointed these tests at revision 2's archived copy until then).
    private static let text = Result { () throws(SpecTableError) -> String in
        do {
            return try String(contentsOf: repositoryRoot.appending(path: "docs/design/DESIGN.md"), encoding: .utf8)
        } catch {
            throw .unreadable(String(describing: error))
        }
    }

    /// The spec's lines, split once per process.
    private static let lines = text.map { $0.components(separatedBy: "\n") }

    /// The rows of every table between the heading that starts with `heading` and the next heading of its level or
    /// above, each row its cells with the surrounding spaces trimmed; each table's header and separator rows are left out.
    static func tables(under heading: String) throws(SpecTableError) -> [[[String]]] {
        let lines = try lines.get()
        guard let start = lines.firstIndex(where: { $0.hasPrefix(heading) }) else {
            throw .missingHeading(heading)
        }
        let level = heading.prefix { $0 == "#" }.count
        var tables: [[[String]]] = []
        var current: [[String]]?
        for line in lines[(start + 1)...] {
            let marks = line.prefix { $0 == "#" }
            if !marks.isEmpty, marks.count <= level, line.dropFirst(marks.count).hasPrefix(" ") {
                break
            }
            if line.hasPrefix("|") {
                current = (current ?? []) + [cells(of: line)]
            } else if let table = current {
                tables.append(Array(table.dropFirst(2)))
                current = nil
            }
        }
        if let table = current {
            tables.append(Array(table.dropFirst(2)))
        }
        return tables
    }

    /// The rows of the first table under the heading that starts with `heading` (for example "### 2.3"), each row
    /// its cells with the surrounding spaces trimmed; the header and the separator row are left out.
    static func table(under heading: String) throws(SpecTableError) -> [[String]] {
        let lines = try lines.get()
        guard let start = lines.firstIndex(where: { $0.hasPrefix(heading) }) else {
            throw .missingHeading(heading)
        }
        var rows: [[String]] = []
        var inTable = false
        for line in lines[(start + 1)...] {
            if line.hasPrefix("#") {
                break
            }
            if line.hasPrefix("|") {
                inTable = true
                rows.append(cells(of: line))
            } else if inTable {
                break
            }
        }
        guard rows.count > 2 else {
            throw .missingTable(heading)
        }
        return Array(rows.dropFirst(2))
    }

    /// The sections whose headings start with `headings` (for example "### 3.14"), each up to the next heading of its
    /// level or above, joined, with every run of whitespace collapsed to one space, so a quotation the spec wraps across
    /// lines reads as one sentence.
    static func prose(of headings: [String]) throws(SpecTableError) -> String {
        let lines = try lines.get()
        var sections: [String] = []
        for heading in headings {
            guard let start = lines.firstIndex(where: { $0.hasPrefix(heading) }) else {
                throw .missingHeading(heading)
            }
            let level = heading.prefix { $0 == "#" }
            let end = lines[(start + 1)...].firstIndex { line in
                let marks = line.prefix { $0 == "#" }
                return !marks.isEmpty && marks.count <= level.count && line.dropFirst(marks.count).hasPrefix(" ")
            } ?? lines.endIndex
            sections.append(lines[start..<end].joined(separator: "\n"))
        }
        return sections.joined(separator: "\n").replacing(/\s+/, with: " ")
    }

    /// The cells of a table row.
    static func cells(of line: String) -> [String] {
        var parts = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        parts.removeFirst()
        if parts.last?.isEmpty == true {
            parts.removeLast()
        }
        return parts
    }

    /// The words in backticks in `cell`, in order.
    static func backticked(_ cell: String) -> [String] {
        cell.matches(of: /`([^`]+)`/).map { String($0.output.1) }
    }

    /// The numbers in `text`, in order ("18.5 / 21" gives 18.5 and 21).
    static func numbers(_ text: String) -> [Double] {
        text.matches(of: /(?:^|[^A-Za-z0-9#.])(\d+(?:\.\d+)?)/).compactMap { Double($0.output.1) }
    }
}

/// Why a spec table could not be read.
enum SpecTableError: Error {
    /// The spec file could not be read; the reason.
    case unreadable(String)
    /// No heading starts with the text.
    case missingHeading(String)
    /// The heading has no table under it.
    case missingTable(String)
}
