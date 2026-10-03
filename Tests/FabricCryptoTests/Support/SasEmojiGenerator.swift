import CryptoKit
import Foundation

/// The generator of `Sources/FabricCrypto/SAS/SasEmojiTable.generated.swift` from the spec's
/// `data-definitions/sas-emoji.json` (backbone G7).
///
/// The stamp test renders the file from the JSON and compares it byte for byte with the checked-in one; on a
/// difference it writes the rendered file to a scratch folder and names it in the failure, so updating the
/// table is copying that file. Translations that the JSON lists as `null` are left out, and invisible format
/// characters (the zero-width non-joiner of some Persian names) are written as `\u{...}` escapes.
enum SasEmojiGenerator {
    /// One entry of the JSON.
    struct Entry {
        /// The six-bit number.
        let number: Int
        /// The emoji.
        let emoji: String
        /// The English description.
        let description: String
        /// Non-null translations by locale identifier.
        let translations: [String: String]
    }

    /// The spec file, located through `.tools/matrix-spec` (the main checkout's when running in a worktree).
    static func definitionURL() throws -> URL {
        try CryptoTestSupport.toolsDirectory().appending(path: "matrix-spec/data-definitions/sas-emoji.json")
    }

    /// The entries of the JSON in file order.
    static func entries(from data: Data) throws -> [Entry] {
        guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw GeneratorError.unexpectedShape
        }
        return try list.map { object in
            guard let number = object["number"] as? Int, let emoji = object["emoji"] as? String,
                let description = object["description"] as? String,
                let translated = object["translated_descriptions"] as? [String: Any]
            else {
                throw GeneratorError.unexpectedShape
            }
            return Entry(
                number: number, emoji: emoji, description: description,
                translations: translated.compactMapValues { $0 as? String })
        }
    }

    /// The lower-case hexadecimal SHA-256 of `data`.
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    /// The complete generated Swift file for a definition.
    static func render(_ data: Data) throws -> String {
        let body = try entries(from: data).map(renderEntry).joined(separator: "\n")
        return """
            // Generated from data-definitions/sas-emoji.json of the Matrix specification by
            // Tests/FabricCryptoTests/Support/SasEmojiGenerator.swift. Do not edit: when the definition changes,
            // `sasEmojiTableMatchesTheSpecDefinition` fails and writes the regenerated file; copy it over this one.

            /// The SAS emoji table of the Matrix specification (spec "SAS method: emoji"; backbone G7: generated
            /// Swift instead of a resource).
            ///
            /// Entry n stands for the six-bit value n; `Sas.emoji` picks seven of them per verification.
            package enum SasEmojiTable {
                /// The lower-case hexadecimal SHA-256 of the `sas-emoji.json` this file was generated from.
                package static let sourceDigest = "\(digest(data))"

                /// The 64 entries in the order of their numbers.
                package static let entries: [SasEmoji] = [
            \(body)
                ]
            }

            """
    }

    /// One `SasEmoji(...)` element.
    private static func renderEntry(_ entry: Entry) -> String {
        let translations = entry.translations.keys.sorted().map { key in
            "                \(literal(key)): \(literal(entry.translations[key] ?? "")),"
        }
        return ([
            "        SasEmoji(",
            "            number: \(entry.number), emoji: \(literal(entry.emoji)), name: \(literal(entry.description)),",
            "            translations: [",
        ] + translations + ["            ]),"]).joined(separator: "\n")
    }

    /// A Swift string literal for `text`.
    private static func literal(_ text: String) -> String {
        let escaped = text.unicodeScalars.map { scalar -> String in
            switch scalar {
            case "\\": "\\\\"
            case "\"": "\\\""
            case _ where scalar.value < 0x20 || scalar.properties.generalCategory == .format:
                "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            default: String(scalar)
            }
        }
        return "\"" + escaped.joined() + "\""
    }

    /// Why a definition could not be read.
    enum GeneratorError: Error {
        /// The JSON is not a list of entries with the expected members.
        case unexpectedShape
    }
}
