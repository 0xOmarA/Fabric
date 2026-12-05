/// The geometry check's parts beyond the shell's fixed frame (DESIGN.md 5.5): the rail's tiles and pitches, the list
/// pane's width, header, selection and section labels, the cards' corners and header hairlines, the readable measure,
/// the hover bar, reactions, the replies bar, the date divider and New line bands, the composer, the typing strip and
/// the right and results cards. Each part is found by its region or by the `GeometryPart` its identifier names, and a
/// part the render does not have is not judged.
extension GeometryAudit {
    /// The checks of every named part of `shown` against `spec.parts`.
    static func partChecks(_ shown: [SidecarView], byID: [Int: SidecarView], sidecar: RenderSidecar, spec: GeometrySpec) -> [GeometryCheck] {
        let parts = spec.parts
        var checks: [GeometryCheck] = []
        checks += railChecks(shown, parts: parts)
        checks += listChecks(shown, parts: parts)
        checks += cardChecks(shown, byID: byID, sidecar: sidecar, spec: spec)
        checks += transcriptChecks(shown, byID: byID, parts: parts)
        checks += composerChecks(shown, byID: byID, parts: parts)
        return checks
    }

    /// The rail's 36 pt tiles at radius 10, its 32 pt space tiles at radius 8, and the pitches of its tab and space
    /// tiles.
    private static func railChecks(_ shown: [SidecarView], parts: GeometryPartSpec) -> [GeometryCheck] {
        var checks: [GeometryCheck] = []
        let tiles = shown.filter { [.railTile, .railTab].contains($0.part) }
        for tile in tiles {
            checks.append(GeometryCheck(element: "rail tile side", measured: tile.frame.width, expected: parts.railTile))
            if let radius = tile.layer.cornerRadius {
                checks.append(GeometryCheck(element: "rail tile radius", measured: radius, expected: parts.railTileRadius))
            }
        }
        for tile in shown where tile.part == .railSpace {
            checks.append(GeometryCheck(element: "rail space tile side", measured: tile.frame.width, expected: parts.railSpaceTile))
            if let radius = tile.layer.cornerRadius {
                checks.append(GeometryCheck(element: "rail space tile radius", measured: radius, expected: parts.railSpaceTileRadius))
            }
        }
        checks += pitchChecks(shown.filter { $0.part == .railTab }, element: "rail tab pitch", expected: parts.railTabPitch)
        checks += pitchChecks(shown.filter { $0.part == .railSpace }, element: "rail space pitch", expected: parts.railSpacePitch)
        return checks
    }

    /// The distance from each part's top to the next one's, in order down the rail.
    private static func pitchChecks(_ tiles: [SidecarView], element: String, expected: Double) -> [GeometryCheck] {
        let sorted = tiles.sorted { $0.frame.y < $1.frame.y }
        return zip(sorted, sorted.dropFirst()).map { above, below in
            GeometryCheck(element: element, measured: below.frame.y - above.frame.y, expected: expected)
        }
    }

    /// The list pane's width within its range, its header, the selection pill's 8 pt inset inside the pane's rims and
    /// radius 6, and the section labels' leading edge.
    private static func listChecks(_ shown: [SidecarView], parts: GeometryPartSpec) -> [GeometryCheck] {
        guard let list = shown.first(where: { $0.region == .listPane }) else {
            return []
        }
        let inset = parts.selectionInset + parts.paneRim
        var checks = [GeometryCheck(element: "list pane width", measured: list.frame.width, range: parts.listWidth)]
        for header in shown where header.part == .listHeader {
            checks.append(GeometryCheck(element: "list header height", measured: header.frame.height, expected: parts.listHeader))
        }
        for pill in shown where pill.part == .listSelection {
            checks.append(GeometryCheck(element: "selection leading inset", measured: pill.frame.x - list.frame.x, expected: inset))
            checks.append(GeometryCheck(element: "selection trailing inset", measured: list.frame.maxX - pill.frame.maxX, expected: inset))
            if let radius = pill.layer.cornerRadius {
                checks.append(GeometryCheck(element: "selection radius", measured: radius, expected: parts.selectionRadius))
            }
        }
        for label in shown where label.part == .listSectionLabel {
            let leading = label.textRuns.first?.frame.x ?? label.frame.x
            checks.append(GeometryCheck(element: "section label leading edge", measured: leading - list.frame.x, expected: parts.sectionLabel + parts.paneRim))
        }
        return checks
    }

    /// The cards' corners in the render's layout (`cardRadius` above the narrow width; 2.9.12's edge corners below it),
    /// the header hairlines at their header's bottom and at one y across side-by-side headers of one height, and the
    /// right card's minimum and the results card's width range.
    private static func cardChecks(_ shown: [SidecarView], byID: [Int: SidecarView], sidecar: RenderSidecar, spec: GeometrySpec) -> [GeometryCheck] {
        let parts = spec.parts
        let floating = Double(sidecar.render.size.width) >= spec.narrowWidth
        var checks: [GeometryCheck] = []
        for card in shown where card.region == .card {
            if let radius = card.layer.cornerRadius {
                checks.append(GeometryCheck(element: "card corner radius", measured: radius, expected: floating ? parts.cardRadius : parts.cardRadiusEdge))
            }
        }
        let hairlines = shown.filter { $0.part == .headerHairline }
        for hairline in hairlines {
            if let header = byID.ancestors(of: hairline).first(where: { $0.region == .conversationHeader }) {
                checks.append(GeometryCheck(element: "header hairline at the header's bottom", measured: header.frame.maxY - hairline.frame.maxY, expected: 0))
            }
        }
        // Headers of one height line their hairlines up (the conversation's and the results card's); the right card's
        // header is Slack's side pane header, one row shorter, so its hairline sits higher by design.
        let headed = hairlines.compactMap { hairline in byID.ancestors(of: hairline).first { $0.region == .conversationHeader }.map { (hairline, $0) } }
        if let (first, firstHeader) = headed.first {
            for (other, header) in headed.dropFirst() where header.frame.height == firstHeader.frame.height {
                checks.append(GeometryCheck(element: "side-by-side header hairlines at one y", measured: other.frame.y - first.frame.y, expected: 0))
            }
        }
        for card in shown where card.part == .rightCard {
            let width = card.frame.width
            checks.append(GeometryCheck(element: "right card width", measured: width, expected: max(width, parts.rightCardMinimum)))
        }
        for card in shown where card.part == .searchResults {
            checks.append(GeometryCheck(element: "results card width", measured: card.frame.width, range: parts.searchResultsWidth))
        }
        return checks
    }

    /// The readable measure, the hover bar (height, cells, rise above its row, trailing inset), reaction pills and their
    /// gaps, the replies bar, and the date divider and New line bands.
    private static func transcriptChecks(_ shown: [SidecarView], byID: [Int: SidecarView], parts: GeometryPartSpec) -> [GeometryCheck] {
        var checks: [GeometryCheck] = []
        for text in shown where text.part == .messageText {
            checks.append(GeometryCheck(element: "text frame beyond the readable measure", measured: max(0, text.frame.width - parts.readableMeasure), expected: 0))
        }
        let rows = shown.filter { $0.region == .tableRow }
        for bar in shown where bar.part == .hoverBar {
            checks.append(GeometryCheck(element: "hover bar height", measured: bar.frame.height, expected: parts.hoverBar))
            if let row = rows.filter({ $0.frame.y >= bar.frame.y }).min(by: { $0.frame.y < $1.frame.y }) {
                checks.append(GeometryCheck(element: "hover bar rise", measured: row.frame.y - bar.frame.y, expected: parts.hoverBarRise))
            }
            if let card = byID.ancestors(of: bar).first(where: { $0.region == .card }) {
                checks.append(GeometryCheck(element: "hover bar trailing inset", measured: card.frame.maxX - bar.frame.maxX, expected: parts.hoverBarInset))
            }
        }
        for cell in shown where cell.part == .hoverCell {
            checks.append(GeometryCheck(element: "hover bar cell", measured: cell.frame.height, expected: parts.hoverCell))
        }
        let pills = shown.filter { $0.part == .reactionPill }
        for pill in pills {
            checks.append(GeometryCheck(element: "reaction pill height", measured: pill.frame.height, expected: parts.reactionPill))
        }
        for line in Dictionary(grouping: pills, by: { $0.frame.y }).values {
            let sorted = line.sorted { $0.frame.x < $1.frame.x }
            for (left, right) in zip(sorted, sorted.dropFirst()) {
                checks.append(GeometryCheck(element: "reaction gap", measured: right.frame.x - left.frame.maxX, expected: parts.reactionGap))
            }
        }
        for bar in shown where bar.part == .repliesBar {
            checks.append(GeometryCheck(element: "replies bar height", measured: bar.frame.height, expected: parts.repliesBar))
        }
        for divider in shown where divider.part == .dateDivider {
            checks.append(GeometryCheck(element: "date divider band", measured: divider.frame.height, expected: parts.dateDivider))
        }
        for line in shown where line.part == .newLine {
            checks.append(GeometryCheck(element: "New line band", measured: line.frame.height, expected: parts.newLine))
        }
        return checks
    }

    /// The composer's insets in its card, its row height (one row or two), Send, and the typing strip.
    private static func composerChecks(_ shown: [SidecarView], byID: [Int: SidecarView], parts: GeometryPartSpec) -> [GeometryCheck] {
        var checks: [GeometryCheck] = []
        for composer in shown where composer.part == .composer {
            checks.append(GeometryCheck(element: "composer height", measured: composer.frame.height, oneOf: parts.composerRows))
            guard let card = byID.ancestors(of: composer).first(where: { $0.region == .card }) else {
                continue
            }
            checks.append(GeometryCheck(element: "composer leading inset", measured: composer.frame.x - card.frame.x, expected: parts.composerSideInset))
            checks.append(GeometryCheck(element: "composer trailing inset", measured: card.frame.maxX - composer.frame.maxX, expected: parts.composerSideInset))
            checks.append(GeometryCheck(element: "composer bottom inset", measured: card.frame.maxY - composer.frame.maxY, expected: parts.composerBottom))
        }
        for send in shown where send.part == .composerSend {
            checks.append(GeometryCheck(element: "composer Send", measured: send.frame.width, expected: parts.composerSend))
        }
        for strip in shown where strip.part == .typingStrip {
            checks.append(GeometryCheck(element: "typing strip height", measured: strip.frame.height, expected: parts.typingStrip))
        }
        return checks
    }
}

/// The values of the parts the geometry check measures beyond the shell's frame, from FabricUI's tokens (2.3 to 2.5).
package struct GeometryPartSpec: Sendable, Equatable {
    /// A rail tile's side (`railTile`).
    package let railTile: Double
    /// A rail tile's radius (`railTileRadius`).
    package let railTileRadius: Double
    /// The rail's tab tile pitch (`railTabPitch`).
    package let railTabPitch: Double
    /// The rail's space tile pitch (`railSpacePitch`).
    package let railSpacePitch: Double
    /// A space tile's side (`railSpaceTile`).
    package let railSpaceTile: Double
    /// A space tile's radius (`railSpaceTileRadius`).
    package let railSpaceTileRadius: Double
    /// The list pane's widths, narrowest to widest (`listWidth`).
    package let listWidth: ClosedRange<Double>
    /// The list header's height (`listHeader`).
    package let listHeader: Double
    /// The selection pill's inset on both sides of the pane, inside its rims (`listRowInset`).
    package let selectionInset: Double
    /// The pane's rim on each side, between which its rows and header lie (`listPaneRim`).
    package let paneRim: Double
    /// The selection pill's radius (`listPillRadius`).
    package let selectionRadius: Double
    /// A section label's leading edge in the pane (`listSectionLabel`).
    package let sectionLabel: Double
    /// A floating card's corner radius (`cardRadius`).
    package let cardRadius: Double
    /// A card's corner radius at the edges below the narrow width (`cardRadiusEdge`).
    package let cardRadiusEdge: Double
    /// The longest text frame (`readableMeasure`).
    package let readableMeasure: Double
    /// The hover bar's height (`hoverBar`).
    package let hoverBar: Double
    /// A hover bar cell's side (`hoverBar`'s cell).
    package let hoverCell: Double
    /// The hover bar's top above its row's top (`hoverBarRise`).
    package let hoverBarRise: Double
    /// The hover bar's trailing edge inside the card's (`hoverBarInset`).
    package let hoverBarInset: Double
    /// A reaction pill's height (`reactionPill`).
    package let reactionPill: Double
    /// The gap between reaction pills (`reactionGap`).
    package let reactionGap: Double
    /// The replies bar's height (`repliesBar`).
    package let repliesBar: Double
    /// The date divider's band (`dateDivider`).
    package let dateDivider: Double
    /// The New line's band (`newLine`).
    package let newLine: Double
    /// The composer to both sides of its card (`composerSideInset`).
    package let composerSideInset: Double
    /// The composer's bottom to its card's (`composerBottom`).
    package let composerBottom: Double
    /// The composer's heights: one row and two (`composerOneRow`, `composerTwoRow`).
    package let composerRows: [Double]
    /// Send's side (`composerSend`).
    package let composerSend: Double
    /// The typing strip's height (`typingStrip`).
    package let typingStrip: Double
    /// The right card's minimum width.
    package let rightCardMinimum: Double
    /// The results card's widths (`searchResultsWidth`).
    package let searchResultsWidth: ClosedRange<Double>

    /// A part spec from its values.
    package init(
        railTile: Double, railTileRadius: Double, railTabPitch: Double, railSpacePitch: Double, railSpaceTile: Double, railSpaceTileRadius: Double,
        listWidth: ClosedRange<Double>, listHeader: Double,
        selectionInset: Double, paneRim: Double, selectionRadius: Double, sectionLabel: Double, cardRadius: Double, cardRadiusEdge: Double, readableMeasure: Double,
        hoverBar: Double, hoverCell: Double, hoverBarRise: Double, hoverBarInset: Double, reactionPill: Double, reactionGap: Double, repliesBar: Double,
        dateDivider: Double, newLine: Double, composerSideInset: Double, composerBottom: Double, composerRows: [Double], composerSend: Double,
        typingStrip: Double, rightCardMinimum: Double, searchResultsWidth: ClosedRange<Double>
    ) {
        self.railTile = railTile
        self.railTileRadius = railTileRadius
        self.railTabPitch = railTabPitch
        self.railSpacePitch = railSpacePitch
        self.railSpaceTile = railSpaceTile
        self.railSpaceTileRadius = railSpaceTileRadius
        self.listWidth = listWidth
        self.listHeader = listHeader
        self.selectionInset = selectionInset
        self.paneRim = paneRim
        self.selectionRadius = selectionRadius
        self.sectionLabel = sectionLabel
        self.cardRadius = cardRadius
        self.cardRadiusEdge = cardRadiusEdge
        self.readableMeasure = readableMeasure
        self.hoverBar = hoverBar
        self.hoverCell = hoverCell
        self.hoverBarRise = hoverBarRise
        self.hoverBarInset = hoverBarInset
        self.reactionPill = reactionPill
        self.reactionGap = reactionGap
        self.repliesBar = repliesBar
        self.dateDivider = dateDivider
        self.newLine = newLine
        self.composerSideInset = composerSideInset
        self.composerBottom = composerBottom
        self.composerRows = composerRows
        self.composerSend = composerSend
        self.typingStrip = typingStrip
        self.rightCardMinimum = rightCardMinimum
        self.searchResultsWidth = searchResultsWidth
    }
}
