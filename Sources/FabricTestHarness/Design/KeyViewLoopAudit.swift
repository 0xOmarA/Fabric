/// DESIGN.md 5.5 `KeyViewLoopAudit` over one render's sidecar: following each view's next key view from the window's
/// initial first responder (or its first enabled control) reaches every enabled, shown control of the surface and
/// comes back to where it started, so a keyboard user can reach everything Tab reaches and never falls off the loop.
///
/// The walk follows `nextKeyView` as AppKit's `nextValidKeyView` does: hidden views and disabled controls are passed
/// over, not stopped at. The titlebar's and toolbar's controls (window buttons, toolbar items) are outside the loop,
/// as in every Mac app without Full Keyboard Access, and a control inside another control (a search field's cancel
/// button) belongs to that control's stop.
package enum KeyViewLoopAudit {
    /// The findings of `sidecar`: one per enabled control the loop never reaches, and one when the loop does not close.
    package static func findings(in sidecar: RenderSidecar) -> [DesignFinding] {
        let controls = sidecar.views.filter { view in
            let ancestors = sidecar.ancestors(of: view)
            return view.control == .enabled && view.visibility == .shown && !([view] + ancestors).contains { $0.region == .toolbar }
                && !ancestors.contains { $0.control != .notAControl }
        }
        guard let start = sidecar.initialKeyView.flatMap(sidecar.view) ?? controls.first else {
            return []
        }
        var visited: Set<Int> = [start.id]
        var current = start
        var closed = false
        for _ in 0...sidecar.views.count {
            guard let next = current.nextKeyView.flatMap(sidecar.view) else {
                break
            }
            if next.id == start.id {
                closed = true
                break
            }
            guard visited.insert(next.id).inserted else {
                break
            }
            current = next
        }
        var findings = controls.filter { !visited.contains($0.id) }.map { control in
            DesignFinding(audit: .keyViewLoop, render: sidecar.render, view: control.id, problem: .unreachableByKeyboard(className: control.className))
        }
        if !closed {
            findings.append(DesignFinding(audit: .keyViewLoop, render: sidecar.render, view: current.id, problem: .keyViewLoopOpen(lastClassName: current.className)))
        }
        return findings
    }
}
