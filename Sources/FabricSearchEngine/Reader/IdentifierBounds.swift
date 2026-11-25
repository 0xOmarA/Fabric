internal import FabricSearch

/// Verifies complete identifier matches against the text retained with each result.
extension MatchPlan {
    /// The text instances that survive identifier verification, or nil when this candidate loses a required group.
    /// The stored text supplies the joiners since the existing index keeps only the words and their positions.
    ///
    /// A file's or a picture's message (`kinds` holds `file` or `image`) is searched by its name, which is found by any run
    /// of its parts as well as whole (V3N-10, lead 2026-11-24): `notes-photo` finds "notes-photo-1.png" and
    /// `colour-tokens` finds "notes-colour-tokens.txt", so a compound term needs no boundary there. In a message's own
    /// words a typed identifier still matches only where it is whole: `retry_backoff_ms` does not find
    /// "old_retry_backoff_ms" or "retry_backoff_ms.bak".
    func checkedInstances(_ matched: MatchInstances, text: String?, kinds: SearchMessageKinds) -> [PhraseInstance]? {
        let named = kinds.contains(.file) || kinds.contains(.image)
        guard !identifierGroups.isEmpty else {
            return instances(matched)
        }
        guard let text else {
            return nil
        }
        let interiors = named ? [] : Self.compoundInteriors(in: text)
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
