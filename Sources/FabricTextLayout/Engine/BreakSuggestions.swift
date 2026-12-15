internal import CoreText
internal import Foundation

/// Core Text can copy the runs of the entire remaining string for each line-break
/// suggestion. On a long, heavily formatted message, ask within groups of complete
/// hard lines. The full typesetter still shapes the chosen range, so drawing,
/// selection and links keep their original UTF-16 coordinates.
struct BreakSuggestions {
    let full: CTTypesetter
    private let groups: [(start: Int, setter: CTTypesetter)]

    /// Number of independent inputs used for break suggestions.
    var groupCount: Int { max(1, groups.count) }

    /// A few typical lines per group amortize creation of each typesetter.
    private static let groupLength = 320

    init(_ string: NSAttributedString) {
        full = CTTypesetterCreateWithAttributedString(string as CFAttributedString)
        guard string.length > 2 * Self.groupLength else {
            groups = []
            return
        }
        let text = string.string as NSString
        let breaks = CharacterSet(charactersIn: "\n\u{2028}")
        var start = 0
        var ranges: [NSRange] = []
        while start + Self.groupLength < text.length {
            let remainder = NSRange((start + Self.groupLength)..<text.length)
            let newline = text.rangeOfCharacter(from: breaks, range: remainder)
            guard newline.location != NSNotFound else { break }
            let end = NSMaxRange(newline)
            ranges.append(NSRange(start..<end))
            start = end
        }
        if start < text.length { ranges.append(NSRange(start..<text.length)) }
        // For just a couple of groups the extra shaping costs more than it saves.
        groups = ranges.count < 3 ? [] : ranges.map { range in
            let part = string.attributedSubstring(from: range)
            return (range.location, CTTypesetterCreateWithAttributedString(part as CFAttributedString))
        }
    }

    private func group(at index: Int) -> (start: Int, setter: CTTypesetter) {
        guard !groups.isEmpty else { return (0, full) }
        var low = 0
        var high = groups.count
        while low + 1 < high {
            let mid = (low + high) / 2
            if groups[mid].start <= index { low = mid } else { high = mid }
        }
        return groups[low]
    }

    func line(from start: Int, width: Double, indent: Double) -> Int {
        let part = group(at: start)
        return CTTypesetterSuggestLineBreakWithOffset(part.setter, start - part.start, width, indent)
    }

    func cluster(from start: Int, width: Double, indent: Double) -> Int {
        let part = group(at: start)
        return CTTypesetterSuggestClusterBreakWithOffset(part.setter, start - part.start, width, indent)
    }
}
