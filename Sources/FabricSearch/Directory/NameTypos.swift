/// One typing mistake in a name (spec T7): a typed term of four letters or more still finds a name a word of which
/// begins with it but for one edit (a letter added, removed or replaced, or two adjacent letters swapped) from its
/// fourth letter on, ranked below the names that begin with it exactly (R12). The first three letters are never
/// corrected, so one or two typed letters, and a third, mean what they say (M24), and the candidates come from one
/// bounded statement on those three letters.
///
/// ```swift
/// NameTypos.begins("marketing", within: "marketnig")   // true: two adjacent letters swapped
/// NameTypos.begins("market", within: "mar")              // false: fewer than four letters typed
/// ```
enum NameTypos {
    /// The letters a term needs before one of them may be wrong.
    static let exactLetters = 3

    /// Whether `word` begins with `term` but for one edit from `term`'s fourth letter on; both already normalised.
    static func begins(_ word: String, within term: String) -> Bool {
        let word = Array(word.unicodeScalars)
        let term = Array(term.unicodeScalars)
        guard term.count > exactLetters, word.count >= exactLetters, word.prefix(exactLetters).elementsEqual(term.prefix(exactLetters)) else {
            return false
        }
        let shortest = max(exactLetters, term.count - 1)
        let longest = min(word.count, term.count + 1)
        guard shortest <= longest else {
            return false
        }
        return (shortest...longest).contains { length in withinOneEdit(Array(word.prefix(length)), term) }
    }

    /// Whether `a` and `b` differ by at most one edit: an insertion, a deletion, a substitution or a swap of two
    /// adjacent scalars.
    static func withinOneEdit(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> Bool {
        if a == b {
            return true
        }
        guard abs(a.count - b.count) <= 1 else {
            return false
        }
        var index = 0
        while index < min(a.count, b.count), a[index] == b[index] {
            index += 1
        }
        if a.count == b.count {
            if a[(index + 1)...].elementsEqual(b[(index + 1)...]) {
                return true
            }
            return index + 1 < a.count && a[index] == b[index + 1] && a[index + 1] == b[index] && a[(index + 2)...].elementsEqual(b[(index + 2)...])
        }
        return a.count > b.count ? a[(index + 1)...].elementsEqual(b[index...]) : b[(index + 1)...].elementsEqual(a[index...])
    }
}
