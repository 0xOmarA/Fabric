/// DESIGN.md 5.5 `GlassTintAudit` over one render's sidecar (2.9.2's tint column, 2.9.7 rules 5 and 6, 2.9.9):
///
/// - `tintColor` is nil on every `NSGlassEffectView`;
/// - a tinted glass control (a glass bezel at a prominence other than `.none`, or the toolbar's `.prominent` style)
///   sits only in an area of the tint column: a card's bottom accessory (Send, a bar's forward action), an inline
///   editor (Save), the call capsule, the call window's three control rows (one area), the ring mirror, and the toolbar
///   (the in-call item);
/// - at most one per area (the `oneTintedGlassControlPerArea` that 1.1 cites);
/// - Send, Save and the bars' forward action are untinted while the window is not key.
package enum GlassTintAudit {
    /// The areas of 2.9.7 rule 6, by the host region that holds them; the call window's three control rows are one area.
    package static let tintAreas: [DesignRegion: TintArea] = [
        .bottomAccessory: .bottomAccessory, .editedRowEditor: .inlineEditor, .callCapsule: .callCapsule, .ringMirror: .ringMirror,
        .callControls: .callWindow, .callAudioControls: .callWindow, .callEndedActions: .callWindow,
    ]

    /// The findings of `sidecar`, in view order, the toolbar's last.
    package static func findings(in sidecar: RenderSidecar) -> [DesignFinding] {
        var findings: [DesignFinding] = []
        var tinted: Set<AreaInstance> = []
        for view in sidecar.views where view.visibility == .shown {
            guard let facts = view.glassFacts else {
                continue
            }
            if case .effectView = view.glass, facts.tintColour != nil {
                findings.append(finding(sidecar, view, .glassTintColour(className: view.className)))
            }
            guard case .bezel = view.glass, facts.isTinted else {
                continue
            }
            let host = sidecar.nearestRegion(of: view)
            guard let host, let region = host.region, let area = tintAreas[region] else {
                findings.append(finding(sidecar, view, .tintOutsideTintColumn(className: view.className, region: host?.region)))
                continue
            }
            let instance = AreaInstance(area: area, host: area == .callWindow ? nil : host.id)
            if !tinted.insert(instance).inserted {
                findings.append(finding(sidecar, view, .secondTintInArea(className: view.className, region: region)))
            }
            if sidecar.keyState == .notKey, area == .bottomAccessory || area == .inlineEditor {
                findings.append(finding(sidecar, view, .tintWhileNotKey(className: view.className)))
            }
        }
        for item in sidecar.toolbarTints.dropFirst() {
            findings.append(DesignFinding(audit: .glassTint, render: sidecar.render, view: nil, problem: .secondTintInArea(className: item.item, region: .toolbar)))
        }
        return findings
    }

    /// A finding of this audit.
    private static func finding(_ sidecar: RenderSidecar, _ view: SidecarView, _ problem: AuditProblem) -> DesignFinding {
        DesignFinding(audit: .glassTint, render: sidecar.render, view: view.id, problem: problem)
    }
}

/// The areas of 2.9.7 rule 6, the unit of the one-tint rule.
package enum TintArea: String, Sendable, Hashable {
    /// A card's bottom accessory.
    case bottomAccessory = "bottom-accessory"
    /// An inline editor.
    case inlineEditor = "inline-editor"
    /// The call capsule.
    case callCapsule = "call-capsule"
    /// The ring mirror.
    case ringMirror = "ring-mirror"
    /// The call window, whose three control rows are one area.
    case callWindow = "call-window"
}

/// One area in one render: the area and the host view that holds it (one card's bottom accessory is not another's).
private struct AreaInstance: Hashable {
    /// The area.
    let area: TintArea
    /// The host view's index; `nil` for the call window, which is one area whatever row holds the control.
    let host: Int?
}
