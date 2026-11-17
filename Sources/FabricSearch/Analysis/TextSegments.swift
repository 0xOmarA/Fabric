internal import Foundation
internal import NaturalLanguage

/// A text cut into what the analyser indexes, in order, each with its position (search spec M1, M2, M20): the system's
/// words; compounds rebuilt from words joined by `_ - . / : @ # + '` with no space; runs of Chinese and Japanese
/// characters, one position per character.
///
/// ```swift
/// TextSegments("PR-1234 is 検索").units
/// // [.compound(0, "PR-1234"), .word(0, "PR", inCompound: true), .word(1, "1234", inCompound: true),
/// //  .word(2, "is", inCompound: false), .hanOrKana(3, ["検", "索"])]
/// ```
struct TextSegments {
    /// One indexed unit.
    enum Unit {
        /// A compound as a whole, at its first part's position.
        case compound(position: Int32, range: Range<String.Index>)
        /// A word of the system's word splitter.
        case word(position: Int32, range: Range<String.Index>, inCompound: Bool)
        /// A run of Chinese or Japanese characters, folded, the first at `position` and each next one position later;
        /// a run continues across the system's word cuts, since these scripts have no word boundaries to respect (M20).
        case hanOrKana(position: Int32, characters: [String])
    }

    /// The characters that join words into a compound (M2).
    static let joiners: Set<Character> = ["_", "-", ".", "/", ":", "@", "#", "+", "'", "\u{2019}"]
    /// The longest run of joiners between two parts of one compound ("://" is three).
    static let longestJoin = 4
    /// The most parts and characters a compound token is made for; a longer compound keeps its parts only.
    static let compoundPartLimit = 32
    /// The most characters a compound token is made for.
    static let compoundLengthLimit = 256

    /// The units, in text order; positions never decrease.
    let units: [Unit]
    /// The number of positions used.
    let positionCount: Int32
    /// Whether the units stopped at the position limit, leaving the rest of the text out.
    let stoppedAtPositionLimit: Bool

    /// The segments of `text`, at most `positionLimit` positions, counting each character and unit visited in `work`.
    init(_ text: String, positionLimit: Int, work: inout AnalysisWork) {
        let limit = Int32(clamping: positionLimit)
        var stopped = false
        let pieces = Self.pieces(of: text, work: &work)
        var units: [Unit] = []
        units.reserveCapacity(pieces.count + 4)
        var position: Int32 = 0
        var index = 0
        while index < pieces.count {
            guard position < limit else {
                stopped = true
                break
            }
            switch pieces[index] {
            case .hanOrKana(let run):
                let all = AnalysisFolding.folded(text[run]).map(String.init)
                let characters = Array(all.prefix(Int(limit - position)))
                stopped = stopped || characters.count < all.count
                work.count(characters.count)
                if !characters.isEmpty {
                    units.append(.hanOrKana(position: position, characters: characters))
                    position = Self.advance(position, by: characters.count)
                }
                index += 1
            case .word(let range):
                var last = index
                var end = range.upperBound
                while last + 1 < pieces.count, case .word(let next) = pieces[last + 1], end <= next.lowerBound,
                    Self.joins(text[end..<next.lowerBound])
                {
                    last += 1
                    end = next.upperBound
                    work.count(1)
                }
                let start = Self.leadingJoinerStart(of: range.lowerBound, in: text)
                let partCount = last - index + 1
                let isCompound = partCount > 1 || start < range.lowerBound
                if isCompound, partCount <= Self.compoundPartLimit, text[start..<end].count <= Self.compoundLengthLimit {
                    units.append(.compound(position: position, range: start..<end))
                }
                for case .word(let part) in pieces[index...last] {
                    guard position < limit else {
                        stopped = true
                        break
                    }
                    units.append(.word(position: position, range: part, inCompound: isCompound))
                    position = Self.advance(position, by: 1)
                }
                index = last + 1
            }
        }
        self.units = units
        self.positionCount = position
        self.stoppedAtPositionLimit = stopped || (index < pieces.count)
    }

    /// A piece before compounds are found.
    private enum Piece {
        /// A run of a system word outside the Chinese and Japanese scripts.
        case word(Range<String.Index>)
        /// A run of Chinese or Japanese characters.
        case hanOrKana(Range<String.Index>)
    }

    /// The most Unicode scalars the system's word splitter is given at once. Its cost grows faster than its input on a
    /// long stretch with no break (a 256 KB hostile text held a test process for four minutes, 2026-11-17), so the text
    /// is handed to it in stretches of at most this many scalars (scalars, not characters: one character can hold
    /// thousands of combining marks), each ending after its last white space when it has one; a word longer than a
    /// stretch is cut where the stretch ends.
    static let splitterStretch = 1_024

    /// The system's words, each split into runs of Chinese and Japanese characters and runs of anything else; pieces
    /// that fold to nothing (a lone presentation selector, a control character) are left out. The splitter sees the
    /// text in stretches of at most `splitterStretch` scalars; a Chinese or Japanese run cut between two stretches is
    /// joined again.
    private static func pieces(of text: String, work: inout AnalysisWork) -> [Piece] {
        var pieces: [Piece] = []
        let tokenizer = NLTokenizer(unit: .word)
        let scalars = text.unicodeScalars
        var start = scalars.startIndex
        while start < scalars.endIndex {
            var end = start
            var count = 0
            var afterLastSpace: String.Index?
            var countAtLastSpace = 0
            while end < scalars.endIndex, count < splitterStretch {
                let isSpace = scalars[end].properties.isWhitespace
                end = scalars.index(after: end)
                count += 1
                work.count(1)
                if isSpace {
                    afterLastSpace = end
                    countAtLastSpace = count
                }
            }
            if end < scalars.endIndex, let afterLastSpace {
                end = afterLastSpace
                count = countAtLastSpace
            }
            work.countSplitterCall(scalars: count)
            split(start..<end, of: text, with: tokenizer, into: &pieces, work: &work)
            start = end
        }
        return pieces
    }

    /// Splits one stretch of `text` with the system's word splitter and adds its pieces.
    private static func split(
        _ stretch: Range<String.Index>, of text: String, with tokenizer: NLTokenizer, into pieces: inout [Piece],
        work: inout AnalysisWork
    ) {
        let part = String(text.unicodeScalars[stretch])
        tokenizer.string = part
        let base = text.utf8.distance(from: text.startIndex, to: stretch.lowerBound)
        var covered = stretch.lowerBound
        tokenizer.enumerateTokens(in: part.startIndex..<part.endIndex) { partRange, _ in
            // The splitter's ranges can end inside a cluster of characters (a lone combining mark after a space), so a
            // range is clipped to start where the last one ended: pieces never overlap and always run forward.
            let lower = max(Self.index(of: partRange.lowerBound, in: part, within: text, at: base), covered)
            let upper = Self.index(of: partRange.upperBound, in: part, within: text, at: base)
            guard lower < upper else {
                return true
            }
            covered = upper
            var runStart = lower
            var runIsHan: Bool?
            var index = lower
            while index < upper {
                let next = text.index(after: index)
                work.count(1)
                let isHan = text[index].unicodeScalars.first.map { AnalysisScript($0) == .hanOrKana } ?? false
                if let current = runIsHan, current != isHan {
                    Self.close(run: runStart..<index, isHan: current, into: &pieces, in: text)
                    runStart = index
                }
                runIsHan = isHan
                index = next
            }
            if let current = runIsHan {
                Self.close(run: runStart..<upper, isHan: current, into: &pieces, in: text)
            }
            return true
        }
    }

    /// The index of `text` that `index` of `part`, a copy of the stretch starting `base` UTF-8 bytes into `text`,
    /// stands for.
    private static func index(of index: String.Index, in part: String, within text: String, at base: Int) -> String.Index {
        text.utf8.index(text.startIndex, offsetBy: base + part.utf8.distance(from: part.startIndex, to: index))
    }

    /// Adds a run, joining a Chinese or Japanese run to the one just before it when nothing lies between them.
    private static func append(_ piece: Piece, to pieces: inout [Piece]) {
        if case .hanOrKana(let run) = piece, case .hanOrKana(let previous) = pieces.last, previous.upperBound == run.lowerBound {
            pieces[pieces.count - 1] = .hanOrKana(previous.lowerBound..<run.upperBound)
        } else {
            pieces.append(piece)
        }
    }

    /// Adds the run that just ended: a Chinese or Japanese run, or a word run unless it folds to nothing.
    private static func close(run: Range<String.Index>, isHan: Bool, into pieces: inout [Piece], in text: String) {
        if isHan {
            append(.hanOrKana(run), to: &pieces)
        } else if !AnalysisFolding.foldsToNothing(text[run]) {
            append(.word(run), to: &pieces)
        }
    }

    /// Whether the text between two words joins them into one compound: one to four joiners, nothing else.
    private static func joins(_ gap: Substring) -> Bool {
        !gap.isEmpty && gap.count <= longestJoin && gap.allSatisfy { joiners.contains($0) }
    }

    /// The start of a compound whose first word begins at `start`: one `@` or `#` just before it, at the text's start
    /// or after a character that is not a letter or digit, belongs to it (`@alice:example.org`, `#design-review`).
    private static func leadingJoinerStart(of start: String.Index, in text: String) -> String.Index {
        guard start > text.startIndex else {
            return start
        }
        let before = text.index(before: start)
        guard text[before] == "@" || text[before] == "#" else {
            return start
        }
        guard before > text.startIndex else {
            return before
        }
        let previous = text[text.index(before: before)]
        return previous.isLetter || previous.isNumber ? start : before
    }

    /// `position` moved on by `count`, stopping at the largest position.
    private static func advance(_ position: Int32, by count: Int) -> Int32 {
        let (sum, overflow) = position.addingReportingOverflow(Int32(clamping: count))
        return overflow ? Int32.max : sum
    }
}

/// A count of the analyser's steps (characters and units visited, tokens made), so a test can bound the work of a
/// large input without a clock.
struct AnalysisWork {
    /// The steps so far.
    private(set) var steps = 0
    /// The calls to the system's word splitter.
    private(set) var splitterCalls = 0
    /// The Unicode scalars handed to the system's word splitter, over every call.
    private(set) var splitterScalars = 0
    /// The most Unicode scalars handed to the system's word splitter in one call.
    private(set) var longestSplitterStretch = 0

    /// Counts `steps` more.
    mutating func count(_ steps: Int) {
        self.steps += steps
    }

    /// Counts one call to the system's word splitter with `scalars` Unicode scalars.
    mutating func countSplitterCall(scalars: Int) {
        splitterCalls += 1
        splitterScalars += scalars
        longestSplitterStretch = max(longestSplitterStretch, scalars)
    }
}
