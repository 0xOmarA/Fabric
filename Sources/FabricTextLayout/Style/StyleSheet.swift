/// The user's text settings that fix how a document is laid out: the base text size and the appearance.
///
/// Every font, indent, spacing and baked colour of a layout derives from these two values (`StyleMetrics`), so a
/// layout result is fully determined by the document, the width and the sheet. The presentation layer builds one
/// sheet from the settings and passes it with every `LayoutRequest`; a settings change makes a new sheet whose
/// `revision` differs, which is what invalidates cached heights and prepared text (the layout key of ES 1.7.8).
///
/// ```swift
/// let sheet = StyleSheet(textSize: try TextSize(points: 15), appearance: .dark)
/// let request = LayoutRequest(document: document, width: width, style: sheet, names: names, details: .allCollapsed)
/// ```
package struct StyleSheet: Sendable, Hashable {
    /// The size of body text; headings, code and large emoji scale from it.
    package let textSize: TextSize
    /// Light or dark: decides the colours baked into the lines (links).
    package let appearance: Appearance

    /// A sheet of `textSize` and `appearance`.
    package init(textSize: TextSize, appearance: Appearance) {
        self.textSize = textSize
        self.appearance = appearance
    }

    /// The default: Slack's 15 pt text in the light appearance.
    package static let standard = StyleSheet(textSize: .standard, appearance: .light)

    /// The identity of everything in this sheet that changes a layout result, for cache keys.
    package var revision: StyleRevision {
        StyleRevision(textSize: textSize, appearance: appearance)
    }
}

/// The identity of a style sheet's layout-relevant settings: equal revisions produce equal layouts of equal
/// documents at equal widths (the `style` part of the layout key, ES 1.7.8).
package struct StyleRevision: Sendable, Hashable {
    /// The sheet's text size.
    let textSize: TextSize
    /// The sheet's appearance.
    let appearance: Appearance
}

/// The base text size in points, limited to what the settings offer.
///
/// The limits keep every derived size positive and every layout bounded: a 0 pt or 10,000 pt font would make
/// Core Text produce degenerate or enormous lines.
package struct TextSize: Sendable, Hashable, Comparable {
    /// The sizes the settings can choose.
    package static let range: ClosedRange<Double> = 9...40
    /// Slack's body size, Fabric's default (DESIGN.md 2.2 `messageBody`).
    package static let standard = TextSize(valid: 15)

    /// The size in points.
    package let points: Double

    /// Validates a size.
    package init(points: Double) throws(StyleSheetError) {
        guard points.isFinite, Self.range.contains(points) else {
            throw .textSizeOutOfRange(points)
        }
        self.points = points
    }

    /// Wraps a size known to be in range.
    private init(valid points: Double) {
        self.points = points
    }

    /// Orders by size.
    package static func < (lhs: TextSize, rhs: TextSize) -> Bool {
        lhs.points < rhs.points
    }
}

/// The system appearance a layout is prepared for.
package enum Appearance: Sendable, Hashable {
    /// Aqua.
    case light
    /// Dark Aqua.
    case dark
}

/// Why a style setting was refused.
package enum StyleSheetError: Error, Sendable, Equatable {
    /// A text size outside `TextSize.range`, or not a finite number.
    case textSizeOutOfRange(Double)
}
