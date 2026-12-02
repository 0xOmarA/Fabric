package import Foundation

/// UTF-16 selection and reading line, saved inside the same sealed value as their draft.
nonisolated package struct DraftEditingPosition: Equatable, Sendable {
    let selection: NSRange
    let firstCharacter: Int
    let lineOffset: Double

    private static let prefix = "<!--fabric-draft-position "
    var header: String {
        "\(Self.prefix)\(selection.location) \(selection.length) \(firstCharacter) \(lineOffset)-->"
    }

    static func unpack(_ value: String) -> (String, Self?) {
        guard value.hasPrefix(prefix), let boundary = value.prefix(180).range(of: "-->") else { return (value, nil) }
        let values = value[value.index(value.startIndex, offsetBy: prefix.count)..<boundary.lowerBound].split(separator: " ")
        let html = String(value[boundary.upperBound...])
        guard values.count == 4, let location = Int(values[0]), let length = Int(values[1]), let first = Int(values[2]),
              let offset = Double(values[3]), location >= 0, length >= 0, first >= 0, offset.isFinite else { return (html, nil) }
        return (html, Self(selection: NSRange(location: location, length: length), firstCharacter: first, lineOffset: offset))
    }
}

package typealias PositionedDraftRead = (read: DraftRead, position: DraftEditingPosition?)
