/// DESIGN.md 5.5 `GlassAudit` over one render's sidecar, with revision 3's rules (2.9.13, 2.9.7):
///
/// - every drawn glass view and glass bezel sits in a host of 5.5's region table: the nearest region its own view or an
///   ancestor names is a host, never content (the field, the rail, the list pane, a card, a card's document view, a
///   table row other than the edited row's editor, the header's title and tab rows, a sheet's content, the Settings
///   window, the docked call bar, the ring mirror), and some region is named at all;
/// - none descends from another glass view (one glass layer at any point, rule 1);
/// - the glass shapes of one host share one container (rule 2);
/// - a glass view holds nothing beside its `contentView` (rule 3);
/// - every glass view holds an enabled control, except a toast, which is a transient confirmation (rule 10);
/// - no view names a region retired with the Messages look.
///
/// The audit reads regions, not class names: a view names its region through its identifier (`DesignRegion.identifier`),
/// and the snapshot gives the system's toolbar and table rows theirs, so a component that moves into the wrong container
/// is caught wherever it moves. The toolbar's glass is the system's, so the container rule skips it.
package enum GlassAudit {
    /// The classes whose glass carries no control by design: C70's toast.
    package static let transientHosts: Set<String> = ["FabricUI.ToastView"]

    /// The findings of `sidecar`, in view order.
    package static func findings(in sidecar: RenderSidecar, transientHosts: Set<String> = GlassAudit.transientHosts) -> [DesignFinding] {
        let tree = SidecarTree(sidecar)
        var findings: [DesignFinding] = []
        for view in sidecar.views where view.visibility == .shown {
            if let region = view.region, region.kind == .retired {
                findings.append(finding(sidecar, view, .retiredRegion(className: view.className, region: region)))
            }
            guard view.glass.isShape else {
                continue
            }
            let ancestors = sidecar.ancestors(of: view)
            switch sidecar.nearestRegion(of: view)?.region?.kind {
            case .none:
                findings.append(finding(sidecar, view, .glassOutsideHost(className: view.className)))
            case .content:
                if let region = sidecar.nearestRegion(of: view)?.region {
                    findings.append(finding(sidecar, view, .glassInContent(className: view.className, region: region)))
                }
            case .host, .retired:
                break
            }
            if ancestors.contains(where: { if case .effectView = $0.glass { true } else { false } }) {
                findings.append(finding(sidecar, view, .glassOnGlass(className: view.className)))
            }
            if let stray = view.glassFacts?.subviewsBesideContent, stray > 0 {
                findings.append(finding(sidecar, view, .glassHoldsStraySubviews(className: view.className, count: stray)))
            }
            if case .effectView = view.glass, !tree.holdsEnabledControl(view), !ancestors.contains(where: { transientHosts.contains($0.className) }) {
                findings.append(finding(sidecar, view, .glassWithoutControl(className: view.className)))
            }
        }
        return findings + containerFindings(in: sidecar)
    }

    /// Rule 2: within each host (the nearest host region's view), every glass shape has the container of the host's
    /// first shape; the toolbar is the system's and is skipped.
    private static func containerFindings(in sidecar: RenderSidecar) -> [DesignFinding] {
        var firstContainer: [Int: Int?] = [:]
        var findings: [DesignFinding] = []
        for view in sidecar.views where view.visibility == .shown && view.glass.isShape {
            guard let host = sidecar.nearestRegion(of: view), let region = host.region, region.kind == .host, region != .toolbar else {
                continue
            }
            let container = view.glassFacts?.container
            guard let first = firstContainer[host.id] else {
                firstContainer[host.id] = .some(container)
                continue
            }
            if first != container || container == nil {
                findings.append(finding(sidecar, view, .glassNotInOneContainer(className: view.className, host: region)))
            }
        }
        return findings
    }

    /// A finding of this audit.
    private static func finding(_ sidecar: RenderSidecar, _ view: SidecarView, _ problem: AuditProblem) -> DesignFinding {
        DesignFinding(audit: .glass, render: sidecar.render, view: view.id, problem: problem)
    }
}

extension GlassKind {
    /// Whether the view draws a glass shape: a glass effect view or a glass bezel (a container draws none itself).
    package var isShape: Bool {
        switch self {
        case .effectView, .bezel: true
        case .notGlass, .container: false
        }
    }
}

/// A sidecar's views by parent, for the audits that look down the tree.
package struct SidecarTree: Sendable {
    /// The sidecar.
    package let sidecar: RenderSidecar
    /// Each view's children's indices.
    private let children: [Int: [Int]]

    /// The tree of `sidecar`.
    package init(_ sidecar: RenderSidecar) {
        self.sidecar = sidecar
        var children: [Int: [Int]] = [:]
        for view in sidecar.views {
            if let parent = view.parent {
                children[parent, default: []].append(view.id)
            }
        }
        self.children = children
    }

    /// Every view under `view`, depth first, `view` excluded.
    package func descendants(of view: SidecarView) -> [SidecarView] {
        var found: [SidecarView] = []
        var pending = children[view.id] ?? []
        var seen: Set<Int> = [view.id]
        while let next = pending.popLast() {
            guard seen.insert(next).inserted, let record = sidecar.view(next) else {
                continue
            }
            found.append(record)
            pending += children[next] ?? []
        }
        return found
    }

    /// Whether a shown, enabled control lies under `view`.
    package func holdsEnabledControl(_ view: SidecarView) -> Bool {
        descendants(of: view).contains { $0.control == .enabled && $0.visibility == .shown }
    }
}
