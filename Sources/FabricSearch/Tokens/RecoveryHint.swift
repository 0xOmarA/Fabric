internal import FabricStore

/// A compact rejection filter on each coverage row. Sorted, truncated HMACs reveal neither
/// plaintext nor the order of the terms. A collision only causes an extra live-event read.
enum RecoveryHint {
    private static let bytes = 3
    // Use the same cut points for stored prefixes and queries. A three-scalar code
    // can straddle a space. Longer codes stay inside a single term.
    private static let widths = [3, 5, 8, 12]

    static func make(_ text: String, key: DerivedKey) -> [UInt8] {
        let scalars = Array(SearchNormalizer.normalize(text).unicodeScalars)
        var keys = Set(words(scalars))
        for i in scalars.indices {
            let c = scalars[i]
            guard !c.properties.isWhitespace else { continue }
            let suffix = scalars[i...]
            if WordEdge.isUnspaced(c) || WordEdge.isHangul(c) {
                keys.insert(prefix(suffix.prefix(1)))
                if suffix.count > 1 { keys.insert(prefix(suffix.prefix(2))) }
            }
            // A sequence may start inside a run of unspaced text. Otherwise only a word
            // beginning, or punctuation (as in #general), can begin an unquoted term.
            guard i == 0 || !ScalarClass(c).isWord || !ScalarClass(scalars[i - 1]).isWord
                || WordEdge.isUnspaced(c) || WordEdge.isUnspaced(scalars[i - 1]) else { continue }
            for width in widths where width <= suffix.count {
                let part = suffix.prefix(width)
                if width > 3 && part.contains(where: { $0.properties.isWhitespace }) { break }
                keys.insert(prefix(part))
            }
        }
        let codes = key.truncatedCodes(for: Array(keys), length: bytes)
        // Empty is reserved for unindexable messages.
        return codes.isEmpty ? [0] : codes.sorted { $0.lexicographicallyPrecedes($1) }.flatMap { $0 }
    }

    /// Test up to three necessary codes. Full words use exact keys. A prefix starts
    /// at an allowed boundary, and a sequence can be anchored on an unspaced scalar.
    static func probes(_ terms: [SearchTerm], group: ResultGroup, key: DerivedKey) -> [[UInt8]] {
        var keys: [[UInt8]] = []
        for term in terms {
            let scalars = Array(term.normalized.unicodeScalars)
            if term.matching == .sequence {
                guard let start = scalars.firstIndex(where: WordEdge.isUnspaced) else { continue }
                keys.append(probe(scalars[start...]))
            } else if group == .wordBeginnings && term.matching == .wordBeginning {
                if scalars.count < 3, let start = scalars.firstIndex(where: WordEdge.isHangul) {
                    keys.append(probe(scalars[start...]))
                } else {
                    keys.append(probe(scalars[...]))
                }
            } else {
                let exact = words(scalars)
                if exact.isEmpty && scalars.count >= 3 { keys.append(probe(scalars[...])) }
                keys.append(contentsOf: exact)
            }
        }
        guard let first = keys.first, let last = keys.last else { return [] }
        return key.truncatedCodes(for: [first, last, keys[keys.count / 2]], length: bytes)
    }

    private static func probe(_ text: ArraySlice<Unicode.Scalar>) -> [UInt8] {
        let part = text.prefix(12).prefix { !$0.properties.isWhitespace }
        let width = widths.last { $0 <= part.count } ?? 3
        return prefix(text.prefix(width))
    }

    private static func words(_ scalars: [Unicode.Scalar]) -> [[UInt8]] {
        scalars.split { !ScalarClass($0).isWord }.map { [1] + String(String.UnicodeScalarView($0)).utf8 }
    }

    private static func prefix(_ scalars: ArraySlice<Unicode.Scalar>) -> [UInt8] {
        [2] + String(String.UnicodeScalarView(scalars)).utf8
    }
}
