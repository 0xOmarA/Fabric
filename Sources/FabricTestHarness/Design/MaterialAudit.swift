/// DESIGN.md 5.5 `MaterialAudit` over one render's sidecar (2.9.5, 2.9.7 rules 5 and 12); with `GlassTintAudit`'s nil
/// `tintColor` rule it is `noFabricBlurOrTintOnGlass`:
///
/// - every `NSVisualEffectView` in the tree is AppKit's own, never Fabric's subclass, and lies under the list wash,
///   which covers it whole; the titlebar's own material is the system's chrome (`GlassScreenCheck` judges it on screen);
/// - no view under the list pane answers `allowsVibrancy = true`;
/// - no shadow, border, `backgroundFilters` or `compositingFilter` on glass or on a view between it and its container;
/// - no translucent layer over a whole card or the whole window except `mediaDim`.
package enum MaterialAudit {
    /// The class of the list wash, which covers the sidebar's system material (2.9.5).
    package static let washClass = "FabricUI.ListWashView"
    /// The colour role of the one full-area dim Fabric draws, under clear glass (2.9.7 rule 12).
    package static let dimRole = "mediaDim"
    /// The share of a card's or the window's area a translucent layer must cover to count as full-area.
    package static let fullArea = 0.9

    /// The findings of `sidecar`, in view order.
    package static func findings(in sidecar: RenderSidecar) -> [DesignFinding] {
        let shown = sidecar.views.filter { $0.visibility == .shown }
        let washes = shown.filter { $0.className == washClass }
        var findings: [DesignFinding] = []
        for view in shown {
            let ancestors = sidecar.ancestors(of: view)
            if view.layer.material == .visualEffectView, !isWindowChrome(view, ancestors: ancestors, root: sidecar.views.first) {
                if case .app = view.origin {
                    findings.append(finding(sidecar, view, .fabricMaterial(className: view.className)))
                } else if !washes.contains(where: { $0.id > view.id && covers($0.frame, view.frame) }) {
                    findings.append(finding(sidecar, view, .uncoveredMaterial(className: view.className)))
                }
            }
            if view.layer.vibrancy == .allows, ([view] + ancestors).contains(where: { $0.region == .listPane }) {
                findings.append(finding(sidecar, view, .vibrancyUnderListPane(className: view.className)))
            }
            if view.glass != .notGlass {
                for effect in view.layer.effects {
                    findings.append(finding(sidecar, view, .effectOnGlass(className: view.className, effect: effect)))
                }
                for between in ancestors.prefix(while: { $0.id != view.glassFacts?.container && $0.glass == .notGlass && $0.region == nil }) {
                    for effect in between.layer.effects {
                        findings.append(finding(sidecar, between, .effectOnGlass(className: between.className, effect: effect)))
                    }
                }
            }
            if isTranslucentFullArea(view, ancestors: ancestors, root: sidecar.views.first) {
                findings.append(finding(sidecar, view, .translucentFullAreaLayer(className: view.className)))
            }
        }
        return findings
    }

    /// Whether `view` is the window frame's own material: AppKit's, a child of the frame view or inside the toolbar,
    /// which is the system's chrome rather than anything Fabric made.
    private static func isWindowChrome(_ view: SidecarView, ancestors: [SidecarView], root: SidecarView?) -> Bool {
        guard case .system = view.origin else {
            return false
        }
        return view.parent == root?.id || ([view] + ancestors).contains { $0.region == .toolbar }
    }

    /// Whether `view` paints a translucent background over most of its card or of the window, and is not `mediaDim`.
    private static func isTranslucentFullArea(_ view: SidecarView, ancestors: [SidecarView], root: SidecarView?) -> Bool {
        let translucent = view.colours.contains { colour in
            colour.slot == .background && colour.source == .colour && colour.colour.alpha > 0.01 && colour.colour.alpha < 0.99 && colour.role != dimRole
        }
        guard translucent, let area = (ancestors.first { $0.region == .card } ?? root) else {
            return false
        }
        let covered = overlap(view.frame, area.frame)
        return area.frame.width * area.frame.height > 0 && covered / (area.frame.width * area.frame.height) >= fullArea
    }

    /// Whether `outer` contains `inner`, within half a point.
    private static func covers(_ outer: DesignRect, _ inner: DesignRect) -> Bool {
        outer.x <= inner.x + 0.5 && outer.y <= inner.y + 0.5 && outer.maxX >= inner.maxX - 0.5 && outer.maxY >= inner.maxY - 0.5
    }

    /// The area two rectangles share.
    private static func overlap(_ first: DesignRect, _ second: DesignRect) -> Double {
        max(0, min(first.maxX, second.maxX) - max(first.x, second.x)) * max(0, min(first.maxY, second.maxY) - max(first.y, second.y))
    }

    /// A finding of this audit.
    private static func finding(_ sidecar: RenderSidecar, _ view: SidecarView, _ problem: AuditProblem) -> DesignFinding {
        DesignFinding(audit: .material, render: sidecar.render, view: view.id, problem: problem)
    }
}
