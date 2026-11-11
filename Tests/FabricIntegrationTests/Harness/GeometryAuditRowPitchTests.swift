import FabricTestHarness
import Testing

/// The list-row rule of `GeometryAudit` (DESIGN.md 5.5): only the table rows of the list pane stand on the list's
/// pitch, so a row elsewhere and a plain view inside the list are never judged by it.
struct GeometryAuditRowPitchTests {
    /// The list pane with a row on the pitch (44 pt), a selected row off it (40 pt), a plain view inside the list
    /// (20 pt, no row) and a row outside the list pane (30 pt): only the selected row is found, with its height.
    @Test func listRowPitchJudgesOnlyTheRowsOfTheListPane() throws {
        // Arrange
        let views = [
            Self.view(0, nil, nil, DesignRect(x: 0, y: 0, width: 1440, height: 900)),
            Self.view(1, 0, .listPane, DesignRect(x: 72, y: 40, width: 260, height: 860)),
            Self.view(2, 1, nil, DesignRect(x: 80, y: 100, width: 244, height: 44), row: .unselected),
            Self.view(3, 1, nil, DesignRect(x: 80, y: 144, width: 244, height: 40), row: .selected),
            Self.view(4, 1, nil, DesignRect(x: 80, y: 184, width: 244, height: 20)),
            Self.view(5, 0, nil, DesignRect(x: 400, y: 100, width: 300, height: 30), row: .unselected),
        ]
        let key = try RenderKey(surface: "fixture", state: "row-pitch", appearance: .light)
        let sidecar = RenderSidecar(
            render: key, set: .a, scale: 2, displayOptions: .standard, transcriptTextSize: 14, media: .ready, views: views, menus: [])

        // Act
        let findings = GeometryAudit.findings(in: sidecar, spec: Self.spec)

        // Assert
        let pitch = findings.filter { finding in
            if case .geometry(let element, _, _) = finding.problem { element == "list row pitch" } else { false }
        }
        #expect(pitch.map(\.problem) == [.geometry(element: "list row pitch", measured: 40, expected: 44)], "\(findings)")
    }

    /// A spec whose list row pitch is 44 pt; the other values judge nothing this test reads.
    static let spec = GeometrySpec(
        band: 40, toolbarItem: 28, searchFieldWidths: 0...10_000, searchFollowsListFrom: 10_000, trafficLightCentres: [], trafficLightTop: 20,
        railWidth: 72, listRowPitch: 44, narrowWidth: 10_000, cardGutter: 0, headerHeight: 87, messageAvatar: 36, messageMargin: 20,
        textColumn: 68,
        parts: GeometryPartSpec(
            railTile: 1, railTileRadius: 1, railTabPitch: 1, railSpacePitch: 1, railSpaceTile: 1, railSpaceTileRadius: 1, listWidth: 0...10_000,
            listHeader: 1, selectionInset: 1, selectionRadius: 1, sectionLabel: 1, cardRadius: 1, cardRadiusEdge: 1, readableMeasure: 1,
            hoverBar: 1, hoverCell: 1, hoverBarRise: 1, hoverBarInset: 1, reactionPill: 1, reactionGap: 1, repliesBar: 1, dateDivider: 1,
            newLine: 1, composerSideInset: 1, composerBottom: 1, composerRows: [1], composerSend: 1, typingStrip: 1, rightCardWidth: 0...10_000,
            searchResultsWidth: 0...10_000))

    /// One shown view of the fixture.
    static func view(_ id: Int, _ parent: Int?, _ region: DesignRegion?, _ frame: DesignRect, row: RowSelection = .notARow) -> SidecarView {
        SidecarView(
            id: id, parent: parent, className: row == .notARow ? "NSView" : "NSTableRowView", origin: .system(framework: "AppKit"), identifier: nil,
            region: region, frame: frame, visibility: .shown, alpha: 1, glass: .notGlass, colours: [], textRuns: [], symbols: [], accessibility: nil,
            nextKeyView: nil, bubble: nil, row: row)
    }
}
