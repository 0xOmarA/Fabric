/// A position in a laid-out text that lies on a grapheme-cluster boundary, as a UTF-16 offset.
///
/// Core Text, AppKit's text input and accessibility all count UTF-16 units, so offsets use them; but an offset
/// that falls inside a cluster (between the halves of a surrogate pair, inside a ZWJ emoji sequence, between a
/// letter and its combining mark) is an invalid range for those APIs (C97). Values of this type are only made by
/// `GraphemeBoundaries` from the attributed string they index, so holding one proves it is a boundary of that
/// text.
package struct TextIndex: Sendable, Hashable, Comparable {
    /// UTF-16 units from the start of the text.
    package let utf16Offset: Int

    /// Wraps an offset already known to be a boundary; only `GraphemeBoundaries` calls this.
    init(boundary utf16Offset: Int) {
        self.utf16Offset = utf16Offset
    }

    /// Orders by offset.
    package static func < (lhs: TextIndex, rhs: TextIndex) -> Bool {
        lhs.utf16Offset < rhs.utf16Offset
    }
}

/// A range of a laid-out text whose both ends are grapheme-cluster boundaries (`TextIndex`).
///
/// Every range FabricTextLayout hands out (line ranges, interactive regions, decorations, hit-test results and
/// snapped selections) is one of these, so drawing, hit-testing, selection and copying never pass Core Text or
/// AppKit a range that splits a cluster.
package struct TextRange: Sendable, Hashable {
    /// The first boundary.
    package let lowerBound: TextIndex
    /// The boundary after the last cluster.
    package let upperBound: TextIndex

    /// A range between two boundaries, ordered so the lower bound never exceeds the upper one.
    init(_ first: TextIndex, _ second: TextIndex) {
        lowerBound = min(first, second)
        upperBound = max(first, second)
    }

    /// The range as UTF-16 offsets, the form `NSRange` and `CFRange` are built from.
    package var utf16Range: Range<Int> {
        lowerBound.utf16Offset..<upperBound.utf16Offset
    }

    /// Whether the range covers no cluster.
    package var isEmpty: Bool {
        lowerBound == upperBound
    }

    /// Whether the two ranges share at least one UTF-16 unit.
    func overlaps(_ other: Range<Int>) -> Bool {
        utf16Range.overlaps(other)
    }
}
