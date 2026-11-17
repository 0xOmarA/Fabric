internal import Foundation

/// A file name safe to show, save under and send (ES 1.5.9, C61), built from any untrusted text.
///
/// The initialiser is total: it keeps the last path component after `/` and `\`; removes control
/// characters, the bidirectional controls (U+061C, U+200E, U+200F, U+202A to U+202E, U+2066 to U+2069) and every
/// other invisible character (Unicode's default-ignorable code points: zero-width spaces and joiners, the word joiner,
/// the byte order mark, the soft hyphen, variation selectors, tags, and the blank fillers U+115F, U+1160, U+2800,
/// U+3164 and U+FFA0); turns each run of white space into one space, so no run of spaces pushes the real extension
/// out of view; removes leading dots and spaces and trailing spaces and dots; normalises to NFC; and cuts the result
/// to at most 200 UTF-8 bytes on a grapheme boundary, keeping the extension. A stem cut to nothing becomes `file` before the kept extension, and
/// nothing left at all becomes `file` plus the sniffed extension, so a name can never be empty, hidden, a
/// path, or spoof its extension with a right-to-left override.
///
/// ```swift
/// SafeFileName(untrusted: "../../\u{202E}gpj.exe", sniffedExtension: .known("exe")).value   // "gpj.exe"
/// ```
package struct SafeFileName: Sendable, Hashable {
    /// The longest name in UTF-8 bytes.
    package static let maximumBytes = 200

    /// The safe name.
    package let value: String

    /// The safe form of `untrusted`; `sniffedExtension` names the fallback when nothing is left.
    package init(untrusted: String, sniffedExtension: SniffedExtension) {
        let leaf = untrusted.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? ""
        let normalised = leaf.precomposedStringWithCanonicalMapping
        let visible = String(String.UnicodeScalarView(normalised.unicodeScalars.filter { !Self.isRemoved($0) }))
        let spaced = Self.collapsingWhiteSpace(visible)
        let leading = spaced.drop { $0 == "." || $0 == " " }
        let trimmed = String(leading.reversed().drop { $0 == "." || $0 == " " }.reversed())
        value = Self.cut(trimmed) ?? Self.fallback(sniffedExtension)
    }

    /// The name when nothing of the untrusted text is left: `file` with the sniffed extension, if any.
    private static func fallback(_ sniffedExtension: SniffedExtension) -> String {
        switch sniffedExtension {
        case .known(let pathExtension): "file.\(pathExtension)"
        case .unknown: "file"
        }
    }

    /// Whether a scalar is removed: a control character, a bidirectional control or an invisible character.
    private static func isRemoved(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control || bidiControls.contains(scalar.value) || scalar.properties.isDefaultIgnorableCodePoint
            || blankFillers.contains(scalar.value)
    }

    /// The blank fillers, which draw nothing yet are neither white space nor default-ignorable.
    private static let blankFillers: Set<UInt32> = [0x115F, 0x1160, 0x2800, 0x3164, 0xFFA0]

    /// `text` with every run of white space (any Unicode space, the no-break ones included) made one ASCII space.
    private static func collapsingWhiteSpace(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        var previousWasSpace = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                if !previousWasSpace {
                    scalars.append(" ")
                }
                previousWasSpace = true
            } else {
                scalars.append(scalar)
                previousWasSpace = false
            }
        }
        return String(scalars)
    }

    /// The bidirectional controls ES 1.5.9 lists.
    private static let bidiControls: Set<UInt32> = Set([0x061C, 0x200E, 0x200F] + Array(0x202A...0x202E) + Array(0x2066...0x2069))

    /// `name` cut to `maximumBytes` on a grapheme boundary, keeping an extension of up to 16 bytes, or `nil`
    /// when nothing is left. A stem whose first grapheme cluster alone exceeds the budget keeps nothing, so
    /// the extension is kept behind `file` rather than left alone as a hidden name such as `.png`.
    private static func cut(_ name: String) -> String? {
        guard name.utf8.count > maximumBytes else {
            return name.isEmpty ? nil : name
        }
        let dot = name.lastIndex(of: ".").flatMap { index -> String.Index? in
            let suffix = name[index...]
            return index != name.startIndex && suffix.utf8.count <= 16 ? index : nil
        }
        let suffix = dot.map { String(name[$0...]) } ?? ""
        let stem = dot.map { String(name[..<$0]) } ?? name
        var total = suffix.utf8.count
        let kept = stem.prefix { character in
            total += character.utf8.count
            return total <= maximumBytes
        }
        guard !kept.isEmpty else {
            return suffix.isEmpty ? nil : "file" + suffix
        }
        return kept + suffix
    }
}

/// The extension content sniffing found, used when an untrusted name leaves nothing.
package enum SniffedExtension: Sendable, Hashable {
    /// An extension without the dot, such as `png`.
    case known(String)
    /// Sniffing found no type with an extension.
    case unknown
}

extension MediaMessage {
    /// The one name a received file is shown, saved, dragged, shared and previewed under (hostile-input audit A5, B2):
    /// `filename` when the message gives one, else `body`, made safe. The card, the Files tab, Quick Look's title and
    /// every file Fabric writes use it, so the name on the card is the name on disk.
    package func fileName(body: String) -> SafeFileName {
        SafeFileName(untrusted: filename ?? body, sniffedExtension: .unknown)
    }
}
