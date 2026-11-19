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
        /// A run of Chinese or Japanese characters, folded, the first at `position` and each next one position later,
        /// each with the range of the character it was folded from; a run continues across the system's word cuts,
        /// since these scripts have no word boundaries to respect (M20).
        case hanOrKana(position: Int32, characters: [String], ranges: [Range<String.Index>])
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

    /// The segments of `text`, at most `positionLimit` positions, counting each character and unit visited in `work`;
    /// `splitter` cuts the text into words (the system's in the app, a test's own in the tests).
    init(
        _ text: String, positionLimit: Int, work: inout AnalysisWork, splitter: any WordSplitting = SystemWordSplitter()
    ) {
        let limit = Int32(clamping: positionLimit)
        var stopped = false
        let pieces = Self.pieces(of: text, splitter: splitter, work: &work)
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
                let all = Self.foldedCharacters(of: run, in: text)
                let characters = Array(all.prefix(max(0, Int(limit - position))))
                stopped = stopped || characters.count < all.count
                work.count(characters.count)
                if !characters.isEmpty {
                    units.append(.hanOrKana(position: position, characters: characters.map(\.text), ranges: characters.map(\.range)))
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
    private static func pieces(of text: String, splitter: any WordSplitting, work: inout AnalysisWork) -> [Piece] {
        var pieces: [Piece] = []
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
            split(start..<end, of: text, with: splitter, into: &pieces, work: &work)
            start = end
        }
        return pieces
    }

    /// Splits one stretch of `text` with `splitter` and adds its pieces. Every word the splitter gives passes through
    /// `checkedRange`, so a splitter that answers with reversed ends, ends outside the stretch or ends inside a Unicode
    /// scalar costs that one word, counted in `work`, never the analysis.
    private static func split(
        _ stretch: Range<String.Index>, of text: String, with splitter: any WordSplitting, into pieces: inout [Piece],
        work: inout AnalysisWork
    ) {
        let part = String(text.unicodeScalars[stretch])
        let base = text.utf8.distance(from: text.startIndex, to: stretch.lowerBound)
        var covered = stretch.lowerBound
        for word in splitter.words(in: part) {
            guard let range = checkedRange(word, in: text, base: base, within: stretch, work: &work) else {
                continue
            }
            // The splitter's words can end inside a cluster of characters (a lone combining mark after a space), so a
            // word is clipped to start where the last one ended: pieces never overlap and always run forward.
            let lower = max(range.lowerBound, covered)
            guard lower < range.upperBound else {
                continue
            }
            let upper = range.upperBound
            covered = upper
            var runStart = lower
            var runIsHan: Bool?
            var index = lower
            while index < upper {
                let next = text.unicodeScalars.index(after: index)
                work.count(1)
                let scalar = text.unicodeScalars[index]
                let isHan = Self.continuesCharacter(scalar) ? runIsHan ?? false : AnalysisScript(scalar) == .hanOrKana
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
        }
    }

    /// Whether `scalar` only continues the character before it (a combining mark, a joiner, a variation selector), so it
    /// stays in that character's run of Chinese and Japanese or of anything else.
    private static func continuesCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .format: true
        default: scalar.properties.isVariationSelector
        }
    }

    /// The range of `text` a word of the splitter stands for, its UTF-8 offsets counted from `base`; nil, counted in
    /// `work.rejectedWords`, when its ends are reversed, fall outside `stretch` or fall inside a Unicode scalar. The one
    /// place the analyser turns the splitter's numbers into a range: it cannot trap.
    static func checkedRange(
        _ word: SplitWord, in text: String, base: Int, within stretch: Range<String.Index>, work: inout AnalysisWork
    ) -> Range<String.Index>? {
        let utf8 = text.utf8
        guard word.lower >= 0, word.lower <= word.upper,
            let lower = utf8.index(utf8.startIndex, offsetBy: base + word.lower, limitedBy: utf8.endIndex),
            let upper = utf8.index(utf8.startIndex, offsetBy: base + word.upper, limitedBy: utf8.endIndex),
            lower >= stretch.lowerBound, upper <= stretch.upperBound,
            lower.samePosition(in: text.unicodeScalars) != nil, upper.samePosition(in: text.unicodeScalars) != nil
        else {
            work.countRejectedWord()
            return nil
        }
        return lower..<upper
    }

    /// The folded characters of a Chinese or Japanese run, each with the range of the character it comes from: the run
    /// folded at once when that keeps one folded character per character, otherwise each character folded alone (a
    /// half-width kana and its voiced mark fold into one character together).
    private static func foldedCharacters(of run: Range<String.Index>, in text: String) -> [(text: String, range: Range<String.Index>)] {
        let slice = text[run]
        let originals = slice.indices.map { $0..<slice.index(after: $0) }
        let folded = AnalysisFolding.folded(slice)
        if folded.count == originals.count {
            return zip(folded, originals).map { (String($0), $1) }
        }
        return originals.flatMap { range in
            AnalysisFolding.folded(text[range]).map { (String($0), range) }
        }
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
    /// or after a scalar that is not a letter or digit, belongs to it (`@alice:example.org`, `#design-review`). Read on
    /// the scalar view, where a word's start is always valid: a stretch can end inside a character (thousands of
    /// combining marks on one letter), and stepping back by characters from there first rounds down to that
    /// character's start, which traps at the text's start.
    private static func leadingJoinerStart(of start: String.Index, in text: String) -> String.Index {
        let scalars = text.unicodeScalars
        guard start > scalars.startIndex, start <= scalars.endIndex else {
            return start
        }
        let before = scalars.index(before: start)
        guard scalars[before] == "@" || scalars[before] == "#" else {
            return start
        }
        guard before > scalars.startIndex else {
            return before
        }
        let previous = scalars[scalars.index(before: before)].properties
        return previous.isAlphabetic || previous.numericType != nil ? start : before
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

    /// The splitter's words left out because their ends were reversed, outside the text or inside a scalar.
    private(set) var rejectedWords = 0

    /// Counts one word of the splitter left out by `TextSegments.checkedRange`.
    mutating func countRejectedWord() {
        rejectedWords += 1
    }

    /// Counts one call to the system's word splitter with `scalars` Unicode scalars.
    mutating func countSplitterCall(scalars: Int) {
        splitterCalls += 1
        splitterScalars += scalars
        longestSplitterStretch = max(longestSplitterStretch, scalars)
    }
}

/// One word of a splitter: UTF-8 byte offsets into the stretch it was given, `lower` to `upper`. Plain numbers, not a
/// range, so a wrong answer is caught by `TextSegments.checkedRange` instead of trapping where the range is made.
struct SplitWord: Hashable {
    /// The offset of its first byte.
    let lower: Int
    /// The offset just after its last byte.
    let upper: Int
}

/// What cuts a stretch of text into words.
protocol WordSplitting {
    /// The words of `part`, in order.
    func words(in part: String) -> [SplitWord]
}

/// The system's word splitter (`NLTokenizer` for words), one per analysis.
final class SystemWordSplitter: WordSplitting {
    /// The tokenizer, reused for every stretch.
    private let tokenizer = NLTokenizer(unit: .word)

    /// The system's words of `part`, as offsets.
    func words(in part: String) -> [SplitWord] {
        tokenizer.string = part
        let utf8 = part.utf8
        return tokenizer.tokens(for: part.startIndex..<part.endIndex).map { range in
            SplitWord(
                lower: utf8.distance(from: utf8.startIndex, to: range.lowerBound),
                upper: utf8.distance(from: utf8.startIndex, to: range.upperBound))
        }
    }
}
