package import Foundation

/// Reads a `Localizable.strings` file into a table of key to template text.
///
/// The bundle build copies these files as they are (`scripts/bundle.sh`, not SwiftPM resources), and the
/// resolver and the locale checks read them through this one function so both see the same table.
package enum L10nTable {
    /// The entries of the strings file at `url`.
    ///
    /// - Throws: `L10nTableError` when the file cannot be read, is not in the `.strings` syntax, or holds
    ///   something other than text values.
    package static func contents(of url: URL) throws(L10nTableError) -> [String: String] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw .unreadable
        }
        do {
            return try PropertyListDecoder().decode([String: String].self, from: data)
        } catch DecodingError.typeMismatch, DecodingError.valueNotFound, DecodingError.keyNotFound {
            throw .notATextTable
        } catch {
            throw .malformed
        }
    }
}

/// Why a strings file could not be turned into a table.
package enum L10nTableError: Error, Sendable, Equatable {
    /// The file could not be read.
    case unreadable
    /// The file is not valid `.strings` syntax.
    case malformed
    /// The file parses but is not a dictionary of text values.
    case notATextTable
}
