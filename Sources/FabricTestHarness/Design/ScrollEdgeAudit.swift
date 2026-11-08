/// DESIGN.md 5.5 `ScrollEdgeAudit` over one render's sidecar: each accessory's live `preferredScrollEdgeEffectStyle`,
/// recorded before the render forced every edge hard (5.4's artefacts), equals 2.9.8's table: hard under the
/// conversation header and the side card's header (the thread, profile and search headers share its slot), automatic
/// above the composer or the bar that replaces it and under the list pane's header. An accessory naming no region the
/// table lists is flagged too, so a new accessory cannot slip past the table.
package enum ScrollEdgeAudit {
    /// 2.9.8's table, by the region the accessory's view names.
    package static let table: [DesignRegion: ScrollEdgeStyle] = [
        .conversationHeader: .hard, .sideCardHeader: .hard, .bottomAccessory: .automatic, .listPane: .automatic,
    ]

    /// The findings of `sidecar`, in accessory order.
    package static func findings(in sidecar: RenderSidecar) -> [DesignFinding] {
        sidecar.scrollEdges.compactMap { edge in
            let expected = edge.region.flatMap { table[$0] }
            guard expected != edge.style else {
                return nil
            }
            return DesignFinding(
                audit: .scrollEdge, render: sidecar.render, view: edge.view,
                problem: .scrollEdgeStyle(accessory: edge.accessory, region: edge.region, found: edge.style, expected: expected))
        }
    }
}
