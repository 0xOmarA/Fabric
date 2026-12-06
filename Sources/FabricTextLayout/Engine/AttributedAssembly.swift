internal import CoreText
internal import Foundation

/// Creates the attributed string of built content: each run's shared attribute dictionary (font, colour,
/// underline, baseline shift, run delegate) and one paragraph style per paragraph.
///
/// The string is created once from `BuiltContent.text`, the same instance the grapheme boundaries come from, and
/// never leaves the layout function that made it except inside the `PreparedText` it typesets. Attributes are set
/// through Core Foundation with the dictionaries `LayoutResources` keeps, so no run pays for bridging a Swift
/// dictionary.
enum AttributedAssembly {
    /// The attributed string of `content` laid out at `width`.
    static func attributedString(
        of content: BuiltContent, metrics: StyleMetrics, width: Double, searchHighlights: [Range<Int>] = []
    ) -> NSAttributedString {
        let string = NSMutableAttributedString(string: content.text)
        let mutable = string as CFMutableAttributedString
        for run in content.runs {
            let attributes = LayoutResources.attributes(for: run.attributes, metrics: metrics)
            CFAttributedStringSetAttributes(mutable, CFRange(run.range), attributes as CFDictionary, true)
            if !searchHighlights.isEmpty, case .glyphs = run.attributes.content {
                applySearchHighlights(searchHighlights, to: run, in: mutable)
            }
        }
        for paragraph in content.paragraphs where !paragraph.range.isEmpty {
            // A tab outside code advances to the next stop of eight body spaces, as Slack's text draws one.
            let interval = paragraph.format.role == .code ? 0 : metrics.tabInterval
            let style = LayoutResources.paragraphStyle(
                direction: paragraph.direction, tabStops: paragraph.format.tabStops(within: width), tabInterval: interval)
            CFAttributedStringSetAttribute(mutable, CFRange(paragraph.range), kCTParagraphStyleAttributeName, style)
        }
        return string
    }

    /// Applies the result ink and face before Core Text measures or breaks the line.
    private static func applySearchHighlights(_ highlights: [Range<Int>], to run: AttributeRun, in string: CFMutableAttributedString) {
        for highlight in highlights where highlight.overlaps(run.range) {
            let overlap = CFRange(highlight.clamped(to: run.range))
            CFAttributedStringSetAttribute(string, overlap, LayoutResources.inkRoleAttribute as CFString, LineInkRole.searchMatch.rawValue as CFString)
            let font = run.attributes.font
            if font.family == .text {
                let markedFont = FontKey(family: font.family, weight: .semibold, slant: font.slant, size: font.size)
                CFAttributedStringSetAttribute(string, overlap, kCTFontAttributeName, LayoutResources.font(for: markedFont))
            }
        }
    }
}

/// Core Foundation ranges from UTF-16 ranges.
extension CFRange {
    /// The range covering `range`.
    init(_ range: Range<Int>) {
        self.init(location: range.lowerBound, length: range.count)
    }
}

/// Indents and tab stops of a paragraph at a given width.
extension ParagraphFormat {
    /// The indents limited to half the width, so a deeply nested paragraph still has at least half the column for
    /// its text.
    func indents(within width: Double) -> ParagraphIndents {
        let limit = width / 2
        return ParagraphIndents(leading: min(leadingIndent, limit), following: min(followingIndent, limit))
    }

    /// The tab stops of the paragraph: the text start after a list marker, the column starts of a table row,
    /// nothing otherwise.
    func tabStops(within width: Double) -> [TextTab] {
        let indents = indents(within: width)
        switch role {
        case .listItem where marker != .none:
            return [TextTab(position: indents.following - marker.distance, alignment: marker.alignment), TextTab(position: indents.following, alignment: .natural)]
        case .listItem:
            return [TextTab(position: indents.following, alignment: .natural)]
        case .tableRow(let columns) where columns > 1:
            let column = max((width - indents.following) / Double(columns), 1)
            return (1..<columns).map { TextTab(position: indents.following + Double($0) * column, alignment: .natural) }
        case .tableRow, .text, .emojiOnly, .code, .rule:
            return []
        }
    }
}

/// The effective indents of a paragraph at one width.
struct ParagraphIndents {
    /// Where the first line starts.
    let leading: Double
    /// Where the following lines start.
    let following: Double
}
