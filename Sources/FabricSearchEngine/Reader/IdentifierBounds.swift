/// Verifies complete identifier matches against the text retained with each result.
extension MatchPlan {
    /// The text instances that survive identifier verification, or nil when this candidate loses a required group.
    /// The stored text supplies the joiners since the existing index keeps only the words and their positions.
    func checkedInstances(_ matched: MatchInstances, text: String?) -> [PhraseInstance]? {
        guard !identifierGroups.isEmpty else {
            return instances(matched)
        }
        guard let text else {
            return nil
        }
        let interiors = Self.compoundInteriors(in: text)
        let valid = matched.all.filter { instance in
            guard phrases.indices.contains(instance.phrase) else { return false }
            let phrase = phrases[instance.phrase]
            guard phrase.wholeCompound else { return true }
            return !interiors.contains(instance.position) && !interiors.contains(instance.position + Int32(phrase.length))
        }
        let proven = Set(valid.map(\.phrase))
        guard identifierGroups.allSatisfy({ $0.contains { proven.contains($0) } }) else {
            return nil
        }
        return valid.compactMap { instance in
            guard instance.column == MatchColumn.text.rawValue else { return nil }
            return PhraseInstance(phrase: instance.phrase, offset: Int(instance.position))
        }
    }

    /// The positions preceded by words in the same compound, using the same cuts as indexing.
    private static func compoundInteriors(in whole: String) -> Set<Int32> {
        let text = AnalysisLimits.prefix(of: whole, utf8Bytes: AnalysisLimits.textBytes)
        var work = AnalysisWork()
        let segments = TextSegments(text, positionLimit: AnalysisLimits.positions, work: &work)
        var interiors: Set<Int32> = []
        var previousEnd: String.Index?
        for unit in segments.units {
            switch unit {
            case .compound: continue
            case .word(let position, let range, _):
                if let previousEnd, previousEnd <= range.lowerBound, TextSegments.joins(text[previousEnd..<range.lowerBound]) {
                    interiors.insert(position)
                }
                previousEnd = range.upperBound
            case .hanOrKana:
                previousEnd = nil
            }
        }
        return interiors
    }
}
