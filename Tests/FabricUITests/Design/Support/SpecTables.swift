import Foundation

/// The tables of `docs/design/DESIGN.md`, read from the repository, so the token tests compare Fabric's tokens with
/// the spec itself rather than with a second copy of it.
enum SpecTables {
    /// The repository root, from this file's location (`Tests/FabricUITests/Design/Support/`).
    static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The spec's text. The tokens these tests check are W14.1's, built to revision 2, so they read revision 2's
    /// copy in `docs/archive/design-r2/` until W14.16 reworks them to revision 3 and points this back at
    /// `docs/design/DESIGN.md` (DESIGN.md 4.3, CR-W14-38).
    static func design() throws -> String {
        try String(contentsOf: repositoryRoot.appending(path: "docs/archive/design-r2/DESIGN.md"), encoding: .utf8)
    }

    /// The rows of the first table under the heading that starts with `heading` (for example "### 2.3"), each row
    /// its cells with the surrounding spaces trimmed; the header and the separator row are left out.
    static func table(under heading: String) throws -> [[String]] {
        let lines = try design().components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix(heading) }) else {
            throw SpecTableError.missingHeading(heading)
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
            throw SpecTableError.missingTable(heading)
        }
        return Array(rows.dropFirst(2))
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
    /// No heading starts with the text.
    case missingHeading(String)
    /// The heading has no table under it.
    case missingTable(String)
}
