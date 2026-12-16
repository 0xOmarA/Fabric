package import FabricCore

/// Where each word position of a text lies, as the analyser that cut the stored tokens cuts it: element `i` is the
/// UTF-16 range of position `i` in the text (S17). The analyser (`search-analyzer`) supplies it; the reader asks it
/// only for the hits of a page.
package protocol SearchWordRanges: Sendable {
    /// The UTF-16 range of every word position of `text`, in position order.
    func wordRanges(of text: UserText) -> [Range<Int>]
}

extension MatchPlan {
    /// What a card marks in a hit's text (S17): every word position a text phrase of the plan matched, a whole word
    /// each, at the best grade it matched with (a compound part's position at most `part`, M11), in text order. A
    /// beginning (`term*`) marks the whole word it begins; a phrase marks each of its words; a Chinese or Japanese pair
    /// marks both its characters. Positions the text no longer has (an analysis since changed) are left out.
    package func marks(_ instances: [PhraseInstance], ranges: [Range<Int>]) -> [MatchSpan] {
        var best: [Int: MatchGrade] = [:]
        var parts: Set<Int> = []
        var accented: Set<Int> = []
        for instance in instances {
            let phrase = phrases[instance.phrase]
            guard case .text = phrase.role else {
                continue
            }
            let last = instance.offset + phrase.length - 1 + (phrase.endsWithPair ? 1 : 0)
            for position in instance.offset...last {
                switch phrase.effect {
                case .grades: best[position] = max(best[position] ?? phrase.grade, phrase.grade)
                case .marksPart: parts.insert(position)
                case .capsAccent: accented.insert(position)
                }
            }
        }
        return Set(best.keys).union(parts).sorted().compactMap { position in
            guard position >= 0, position < ranges.count else {
                return nil
            }
            var grade = best[position] ?? .part
            if accented.contains(position) {
                grade = min(grade, .folded)
            }
            return MatchSpan(range: ranges[position], grade: parts.contains(position) ? min(grade, .part) : grade)
        }
    }
}

extension MatchPhrase {
    /// Whether its last token is a pair of Chinese or Japanese characters, which covers the next position too.
    var endsWithPair: Bool {
        tokens.last?.hasPrefix(TokenMark.cjkPair.storagePrefix) ?? false
    }
}

/// The analyser's word positions mark the hits (`SearchAnalyzer.wordRanges(of:)`, made in the tokens' own pass).
extension SearchAnalyzer: SearchWordRanges {}
