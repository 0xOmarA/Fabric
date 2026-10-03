/// The grapheme-cluster boundaries of one laid-out text as UTF-16 offsets, and the snapping built on them.
///
/// The boundaries come from the Swift `String` the attributed string was created from, so they index exactly
/// the UTF-16 units Core Text sees (ES 1.7.8: every range is computed from the same string instance). Swift's
/// `Character` is an extended grapheme cluster, the unit every user-visible string operation uses (RENDER-08).
struct GraphemeBoundaries {
    /// Strictly increasing offsets, starting at zero and ending at the text's UTF-16 length.
    private let offsets: [Int]

    /// The boundaries of `text`.
    init(_ text: String) {
        offsets = text.reduce(into: [0]) { boundaries, character in
            boundaries.append((boundaries.last ?? 0) + character.utf16.count)
        }
    }

    /// The text's length in UTF-16 units.
    var length: Int {
        offsets.last ?? 0
    }

    /// The whole text.
    var all: TextRange {
        TextRange(TextIndex(boundary: 0), TextIndex(boundary: length))
    }

    /// The last boundary at or before `offset`, after clamping it into the text.
    func floor(_ offset: Int) -> TextIndex {
        let clamped = clamp(offset)
        let position = firstPosition(atOrAfter: clamped)
        let exact = offsets.indices.contains(position) && offsets[position] == clamped
        let index = exact ? position : position - 1
        return TextIndex(boundary: offsets.indices.contains(index) ? offsets[index] : 0)
    }

    /// The first boundary at or after `offset`, after clamping it into the text.
    func ceil(_ offset: Int) -> TextIndex {
        let position = firstPosition(atOrAfter: clamp(offset))
        return TextIndex(boundary: offsets.indices.contains(position) ? offsets[position] : length)
    }

    /// The smallest boundary-aligned range that contains `range`: its lower end moves back and its upper end
    /// forward to the nearest boundary, so a cluster is either wholly inside or wholly outside.
    func snap(_ range: Range<Int>) -> TextRange {
        TextRange(floor(range.lowerBound), ceil(range.upperBound))
    }

    /// The end of a line that starts at the boundary `start`, given the character count Core Text suggests and
    /// the paragraph's end `limit` (a boundary).
    ///
    /// The end is moved forward to a boundary, so a suggestion that splits a cluster (a hard break after the
    /// `\r` of `\r\n`, a squeeze break inside a ZWJ sequence) keeps the cluster on this line; it always lies
    /// after `start`, so every line holds at least one cluster and typesetting makes progress.
    func lineEnd(start: Int, suggestedCount: Int, limit: Int) -> Int {
        min(ceil(start + max(suggestedCount, 1)).utf16Offset, limit)
    }

    /// `offset` limited to the text.
    private func clamp(_ offset: Int) -> Int {
        min(max(offset, 0), length)
    }

    /// The position in `offsets` of the first boundary at or after `offset` (binary search; `offsets.count` when
    /// every boundary is smaller).
    private func firstPosition(atOrAfter offset: Int) -> Int {
        var low = 0
        var high = offsets.count
        while low < high {
            let middle = low + (high - low) / 2
            if offsets[middle] < offset {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }
}
