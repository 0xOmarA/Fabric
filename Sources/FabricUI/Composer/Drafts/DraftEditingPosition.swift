package import Foundation
internal import FabricRichText

/// UTF-16 selection and reading line, saved inside the same sealed value as their draft.
nonisolated package struct DraftEditingPosition: Equatable, Sendable {
    let selection: NSRange
    let firstCharacter: Int
    let lineOffset: Double

    // Sending trims outer blank lines. A draft needs those lines and the final
    // paragraph's style, which has no character to carry it in the saved HTML.
    var leading = 0
    var trailing = 0
    var lastParagraph: ComposerParagraph?

    private var marker: String {
        switch lastParagraph?.block {
        case .none: "plain"
        case .quote: lastParagraph?.keepsEmptyQuoteLine == true ? "explicit" : "quote"
        case .bulletedItem: "bullet"
        case .numberedItem(let start): "n\(start.value)"
        case .codeBlock(.unspecified): "code"
        case .codeBlock(.named(let name)): "code.\(Data(name.rawValue.utf8).base64EncodedString())"
        case .heading(let level): "h\(level.rawValue)"
        case .divider: "divider"
        }
    }

    private static func block(_ marker: Substring) -> ComposerBlock? {
        switch marker {
        case "quote", "explicit": return .quote
        case "bullet": return .bulletedItem
        case "code": return .codeBlock(.unspecified)
        case "divider": return .divider
        default:
            if marker.first == "n", let n = Int(marker.dropFirst()), let start = try? ListStart(n) { return .numberedItem(start) }
            if marker.first == "h", let n = Int(marker.dropFirst()), let level = HeadingLevel(rawValue: n) { return .heading(level) }
            if marker.hasPrefix("code."), let bytes = Data(base64Encoded: String(marker.dropFirst(5))),
               let name = try? CodeLanguageName(String(decoding: bytes, as: UTF8.self)) { return .codeBlock(.named(name)) }
            return nil
        }
    }

    private static let prefix = "<!--fabric-draft-position "
    var header: String {
        let base = "\(Self.prefix)\(selection.location) \(selection.length) \(firstCharacter) \(lineOffset)"
        guard leading > 0 || trailing > 0 else { return base + "-->" }
        return "\(base) \(leading) \(trailing) \(marker) \(lastParagraph?.depth ?? 0) \(lastParagraph?.quoted == true ? 1 : 0)-->"
    }

    static func unpack(_ value: String) -> (String, Self?) {
        guard value.hasPrefix(prefix), let boundary = value.prefix(180).range(of: "-->") else { return (value, nil) }
        let values = value[value.index(value.startIndex, offsetBy: prefix.count)..<boundary.lowerBound].split(separator: " ")
        let html = String(value[boundary.upperBound...])
        guard values.count == 4 || values.count == 9, let location = Int(values[0]), let length = Int(values[1]), let first = Int(values[2]),
              let offset = Double(values[3]), location >= 0, length >= 0, first >= 0, offset.isFinite else { return (html, nil) }
        var result = Self(selection: NSRange(location: location, length: length), firstCharacter: first, lineOffset: offset)
        if values.count == 9, let leading = Int(values[4]), let trailing = Int(values[5]), let depth = Int(values[7]),
           (0...65536).contains(leading), (0...65536 - leading).contains(trailing) {
            result.leading = leading
            result.trailing = trailing
            if let block = block(values[6]) {
                result.lastParagraph = ComposerParagraph(block, depth: depth, quoted: values[8] == "1", keepsEmptyQuoteLine: values[6] == "explicit")
            }
        }
        return (html, result)
    }
}

package typealias PositionedDraftRead = (read: DraftRead, position: DraftEditingPosition?)
