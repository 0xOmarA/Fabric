import AppKit
import FabricComponents
import FabricTestHarness
import FabricUI

/// What the message-action renders' sidecars record of the hover bar, the open thread root's bar and the delete modal's
/// buttons (DESIGN.md C40, C51, C68), for the render tests' checks: each reads the sidecar's views, never the picture.
enum MessageActionsSidecar {
    /// The shown hover bar's view (`fabric.part.hover-bar`), if the render shows one.
    static func hoverBar(in sidecar: RenderSidecar) -> SidecarView? {
        sidecar.views.first { $0.part == .hoverBar && $0.visibility == .shown }
    }

    /// The shown hover bar's cells, leading to trailing.
    static func hoverCells(in sidecar: RenderSidecar) -> [SidecarView] {
        guard let bar = hoverBar(in: sidecar) else {
            return []
        }
        return sidecar.views.filter { view in
            view.part == .hoverCell && view.visibility == .shown && sidecar.ancestors(of: view).contains { $0.id == bar.id }
        }.sorted { $0.frame.x < $1.frame.x }
    }

    /// The emoji the hover bar's cells draw, leading to trailing: the cells whose title is text.
    static func hoverEmoji(in sidecar: RenderSidecar) -> [String] {
        hoverCells(in: sidecar).compactMap { $0.textRuns.first?.text }
    }

    /// The glass shapes under the shown hover bar.
    static func hoverGlass(in sidecar: RenderSidecar) -> [SidecarView] {
        guard let bar = hoverBar(in: sidecar) else {
            return []
        }
        return sidecar.views.filter { view in
            view.glass.isShape && view.visibility == .shown && sidecar.ancestors(of: view).contains { $0.id == bar.id }
        }
    }

    /// The GlassAudit findings about the hover bar's glass.
    static func hoverGlassFindings(in sidecar: RenderSidecar) -> [DesignFinding] {
        let glass = Set(hoverGlass(in: sidecar).map(\.id))
        return GlassAudit.findings(in: sidecar).filter { $0.view.map(glass.contains) == true }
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
