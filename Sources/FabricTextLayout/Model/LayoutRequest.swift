package import FabricRichText

/// Everything one layout needs: the document, the column width, the style sheet, the pill names and which
/// `details` blocks are open (ES 1.7.8).
///
/// A request is `Sendable` so a batch can be measured in parallel off the main actor; the `NSAttributedString`
/// built from it never leaves the function that lays it out. Equal requests produce equal results on every
/// thread (`measurementIsDeterministicAcrossThreads`).
///
/// ```swift
/// let request = LayoutRequest(document: document, width: try LayoutWidth(points: 600), style: .standard,
///                             names: memberNames, details: .allCollapsed)
/// let heights = await TextLayoutEngine.measure([request])
/// ```
package struct LayoutRequest: Sendable {
    /// The sanitised content to lay out.
    package let document: RichDocument
    /// The column width.
    package let width: LayoutWidth
    /// Text size and appearance.
    package let style: StyleSheet
    /// The names pills show, looked up synchronously from the member store's snapshot; an unknown name falls back
    /// to the pill's link text (ES 1.7.4).
    package let names: any MentionNameLookup
    /// Which `details` blocks show their body.
    package let details: DetailsDisclosure
    /// The edge shared with surrounding content. Nil follows each paragraph's writing direction.
    package let alignmentDirection: TextDirection?
    /// Locates emphasized search words in the rendered string by UTF-16 offsets.
    let searchHighlights: (@Sendable (String) -> [Range<Int>])?
    /// A quiet mark after the last word, such as "(edited)" (C-405); nil for none.
    package let trailingMark: TrailingTextMark?
    /// Where an excerpt starts: the UTF-16 offset, in the text the document lays out as, of the line it begins with,
    /// laid out with "…" in front for what is left out above (a search result folded around its match); nil lays out
    /// the whole text.
    package var excerptStart: Int?

    /// A request.
    package init(
        document: RichDocument, width: LayoutWidth, style: StyleSheet, names: any MentionNameLookup,
        details: DetailsDisclosure, searchHighlights: (@Sendable (String) -> [Range<Int>])? = nil,
        trailingMark: TrailingTextMark? = nil, alignmentDirection: TextDirection? = nil
    ) {
        self.document = document
        self.width = width
        self.style = style
        self.names = names
        self.details = details
        self.alignmentDirection = alignmentDirection
        self.searchHighlights = searchHighlights
        self.trailingMark = trailingMark
    }
}

/// A quiet word after a message's last word (DESIGN C61's "(edited)"): its own size, the meta ink, after the last
/// paragraph's last word, or on a line of its own after any other last block.
package struct TrailingTextMark: Sendable, Hashable {
    /// The words, already localized.
    package let text: String
    /// The type size.
    package let pointSize: Double

    /// A mark of `text` at `pointSize`.
    package init(text: String, pointSize: Double) {
        self.text = text
        self.pointSize = pointSize
    }
}

/// A column width in whole points (ES 1.7.8: widths are rounded so a one-pixel resize jitter does not
/// invalidate every cached height).
package struct LayoutWidth: Sendable, Hashable, Comparable {
    /// The widths a layout accepts; wider than any display, narrow enough that indents always leave room.
    package static let range = 1...16_384

    /// The narrowest width, one point: a column so narrow that every cluster gets its own line.
    package static let narrowest = LayoutWidth(valid: range.lowerBound)

    /// The width in points.
    package let points: Int

    /// The width of a column of `points`, rounded to the nearest whole point.
    package init(points: Double) throws(LayoutWidthError) {
        let rounded = points.rounded()
        guard rounded.isFinite, Double(Self.range.lowerBound)...Double(Self.range.upperBound) ~= rounded else {
            throw .outOfRange(points)
        }
        self.points = Int(rounded)
    }

    /// Wraps a width known to be in range.
    private init(valid points: Int) {
        self.points = points
    }

    /// Orders by width.
    package static func < (lhs: LayoutWidth, rhs: LayoutWidth) -> Bool {
        lhs.points < rhs.points
    }
}

/// Which `details` blocks of a document are open.
///
/// `details` is collapsed by default (ES 1.7.2); the timeline opens one when its disclosure region is clicked.
/// The open set is part of the request, so a caller that caches layouts includes it in the key (a content
/// revision bump is enough).
package enum DetailsDisclosure: Sendable, Hashable {
    /// Every `details` block shows only its summary.
    case allCollapsed
    /// The listed blocks show their body; the others stay collapsed.
    case expanded(Set<DetailsID>)

    /// Whether the block `id` shows its body.
    func state(of id: DetailsID) -> DisclosureState {
        switch self {
        case .allCollapsed: .collapsed
        case .expanded(let open): open.contains(id) ? .expanded : .collapsed
        }
    }
}

/// Why a layout width was refused.
package enum LayoutWidthError: Error, Sendable, Equatable {
    /// The width, once rounded, is outside `LayoutWidth.range` or is not a finite number.
    case outOfRange(Double)
}
