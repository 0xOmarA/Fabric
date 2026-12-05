import FabricTestHarness
import FabricUI
import Foundation

/// The geometry check's values from FabricUI's `FabricMetric` (DESIGN.md 5.5: "against FabricMetric, never a second
/// copy of a token"), and the system's traffic-light positions under the compact toolbar that 5.5 states.
enum GeometrySpecs {
    /// The traffic lights' centres from the left under the compact toolbar (5.5).
    static let trafficLightCentres: [Double] = [19, 42, 65]
    /// Their centre from the top (5.5).
    static let trafficLightTop: Double = 20

    /// The spec for `sidecar`'s render: the medium list size of set A (sets F vary it and name the size in their
    /// variant), the floating layout only where `ShellLayout.floatingAllowed` permits it.
    static func fabric(for sidecar: RenderSidecar) -> GeometrySpec {
        let size = listSize(of: sidecar.render.variant)
        let margin = Double(FabricMetric[.messageMargin])
        let avatar = Double(FabricMetric[.messageAvatar])
        let anchor = Double(FabricMetric[.railWidth]) + number(.listWidth, at: 0)
        let halfControl = value(.toolbarItem) / 2
        let floor = value(.bandArrowsFloor) + number(.backForward, at: 2) + number(.backForward, at: 1) + halfControl
        let end = Double(sidecar.render.size.width) - value(.bandHelpTrailing) - halfControl - value(.space8)
        let leading = min(anchor, max(floor, end - number(.searchFieldWidth, at: 0)))
        return GeometrySpec(
            band: Double(FabricMetric[.toolbarBand]), toolbarItem: Double(FabricMetric[.toolbarItem]),
            searchFieldWidths: number(.searchFieldWidth, at: 0)...number(.searchFieldWidth, at: 1), searchLeading: leading,
            trafficLightCentres: trafficLightCentres, trafficLightTop: trafficLightTop, railWidth: Double(FabricMetric[.railWidth]),
            listRowPitch: Double(FabricMetric.listValue(.listRowPitch, size)),
            narrowWidth: ShellLayout.floatingAllowed ? Double(FabricMetric[.narrowWidth]) : .infinity, cardGutter: Double(FabricMetric[.cardGutter]),
            headerHeight: Double(FabricMetric[.headerHeight]), messageAvatar: avatar, messageMargin: margin,
            textColumn: margin + avatar + Double(FabricMetric[.avatarToText]), parts: parts(listSize: size))
    }

    /// The named parts' values (2.3 to 2.5); a token whose table gives a range (`listWidth`,
    /// `searchResultsWidth`) is read as its narrowest and widest values.
    static func parts(listSize: ListSize) -> GeometryPartSpec {
        GeometryPartSpec(
            railTile: value(.railTile), railTileRadius: value(.railTileRadius), railTabPitch: value(.railTabPitch), railSpacePitch: value(.railSpacePitch),
            railSpaceTile: value(.railSpaceTile), railSpaceTileRadius: value(.railSpaceTileRadius),
            listWidth: range(.listWidth, from: 1, to: 2), listHeader: value(.listHeader), selectionInset: value(.listRowInset), paneRim: value(.listPaneRim),
            selectionRadius: Double(FabricMetric.listValue(.listPillRadius, listSize)), sectionLabel: value(.listSectionLabel),
            cardRadius: value(.cardRadius), cardRadiusEdge: value(.cardRadiusEdge), readableMeasure: value(.readableMeasure), hoverBar: value(.hoverBar),
            hoverCell: number(.hoverBar, at: 1), hoverBarRise: value(.hoverBarRise), hoverBarInset: value(.hoverBarInset), reactionPill: value(.reactionPill),
            reactionGap: value(.reactionGap), repliesBar: value(.repliesBar), dateDivider: value(.dateDivider), newLine: value(.newLine),
            composerSideInset: value(.composerSideInset), composerBottom: value(.composerBottom),
            composerRows: [value(.composerOneRow), value(.composerTwoRow)], composerSend: value(.composerSend), typingStrip: value(.typingStrip),
            rightCardMinimum: number(.rightCardWidth, at: 1), searchResultsWidth: range(.searchResultsWidth, from: 1, to: 2))
    }

    /// A token's first value.
    private static func value(_ token: MetricToken) -> Double {
        Double(FabricMetric[token])
    }

    /// A token's value at `index` of its table, or its first value when the table has fewer.
    private static func number(_ token: MetricToken, at index: Int) -> Double {
        token.numbers.indices.contains(index) ? Double(token.numbers[index]) : value(token)
    }

    /// The range a token's table gives from its value at `low` to its value at `high`.
    private static func range(_ token: MetricToken, from low: Int, to high: Int) -> ClosedRange<Double> {
        let lower = number(token, at: low)
        let upper = number(token, at: high)
        return min(lower, upper)...max(lower, upper)
    }

    /// The list size a render's variant names (`list-small`, `list-large`), medium otherwise.
    static func listSize(of variant: String?) -> ListSize {
        switch variant {
        case "list-small": .small
        case "list-large": .large
        default: .medium
        }
    }
}
