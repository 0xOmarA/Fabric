import AppKit
import FabricComponents
import FabricTestHarness
import FabricUI
import Testing

/// What the message-action renders' sidecars record of the hover bar, the open thread root's bar and the delete modal's
/// buttons (DESIGN.md C40, C51, C68), for the render tests' checks: each reads the sidecar's views, never the picture.
enum MessageActionsSidecar {
    /// The solid floating bar and its cells as drawn, with or without the account's one-click reactions.
    @MainActor
    static func expectHoverBar(in sidecar: RenderSidecar, emoji: [String]) throws {
        let bars = sidecar.views.filter { $0.part == .hoverBar && $0.visibility == .shown }
        let bar = try #require(bars.first, "\(sidecar.render)")
        let children = sidecar.views.filter { view in
            view.visibility == .shown && sidecar.ancestors(of: view).contains { $0.id == bar.id }
        }
        let cells = children.filter { $0.part == .hoverCell }.sorted { $0.frame.x < $1.frame.x }
        let separator = emoji.isEmpty ? 0 : TimelineHoverBar.separatorSpace * 2 + 1
        let width = TimelineHoverBar.inset * 2 + CGFloat(cells.count) * TimelineHoverBar.cellSide + separator
        #expect(bars.count == 1 && bar.region == .floatingControls, "\(sidecar.render)")
        #expect(!bar.glass.isShape && !children.contains { $0.glass.isShape }, "\(sidecar.render)")
        #expect(cells.count == emoji.count + 5 && bar.frame.width == Double(width), "\(sidecar.render)")
        #expect(cells.compactMap { $0.textRuns.first?.text } == emoji, "\(sidecar.render)")
    }

    /// The shown bars of open thread roots (`TimelineRowView.threadRootBarIdentifier`), each with the row view it is
    /// drawn in.
    @MainActor
    static func threadRootBars(in sidecar: RenderSidecar) -> [(bar: SidecarView, row: SidecarView?)] {
        sidecar.views.filter { $0.identifier == TimelineRowView.threadRootBarIdentifier.rawValue && $0.visibility == .shown }.map { bar in
            (bar, bar.parent.flatMap(sidecar.view))
        }
    }

    /// The views under the delete modal's card (`fabric.delete-modal`), the card included.
    static func deleteModal(in sidecar: RenderSidecar) -> [SidecarView] {
        guard let card = sidecar.views.first(where: { $0.identifier == "fabric.delete-modal" && $0.visibility == .shown }) else {
            return []
        }
        return [card] + SidecarTree(sidecar).descendants(of: card)
    }
}
