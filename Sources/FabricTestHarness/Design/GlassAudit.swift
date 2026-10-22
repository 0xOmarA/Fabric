/// DESIGN.md 5.5 `GlassAudit` over one render's sidecar: every glass view, glass container and glass bezel that is
/// drawn sits inside an allowed host (DESIGN.md 2.9: toolbar, composer container, edit field group, floating button
/// host, details top bar and tabs, Photos bottom bar, tapback picker panel, photo grid controls, call controls, invite
/// bar, New Message capsule), and none descends from the transcript's document view, a table row, a card or the
/// conversation header.
///
/// The audit reads regions, not class names: a view names its region through its identifier
/// (`DesignRegion.identifier`), and the snapshot gives the system's toolbar and table rows theirs, so a component
/// that moves into the wrong container is caught wherever it moves.
package enum GlassAudit {
    /// The findings of `sidecar`, in view order.
    package static func findings(in sidecar: RenderSidecar) -> [DesignFinding] {
        sidecar.views.compactMap { view in
            guard view.glass != .notGlass, view.visibility == .shown else {
                return nil
            }
            let chain = [view] + sidecar.ancestors(of: view)
            if let content = chain.compactMap(\.region).first(where: \.isContent) {
                return DesignFinding(
                    audit: .glass, render: sidecar.render, view: view.id, problem: .glassInContent(className: view.className, region: content))
            }
            guard chain.contains(where: { $0.region.map { !$0.isContent } ?? false }) else {
                return DesignFinding(audit: .glass, render: sidecar.render, view: view.id, problem: .glassOutsideHost(className: view.className))
            }
            return nil
        }
    }
}
