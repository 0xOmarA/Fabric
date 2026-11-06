import FabricTestHarness
import FabricUI
import Foundation

/// DESIGN.md 5.5 `ThemeDriftCheck` over one render (2.6.13, 2.9.4): every sampled pixel of the field and the list pane,
/// in OKLCH, has lightness and chroma at or under its region's ceilings and, when its chroma is at or above the floor,
/// a hue inside the band. Samples come from the regions the sidecar names (the field's `FieldView`, the list pane's
/// `ListWashView` or a view naming `list-pane`), inset 2 pt, on a 6 pt grid, at points where the region's own view is
/// the topmost view that draws anything: text, symbols, marks, avatars, rail tiles, cards and glass drawn over it are
/// excluded that way. The pixels are the plain pass (5.4 step 5).
///
/// The check lives on the test side because the limits are FabricUI's data (`FabricTheme.driftLimits`): the harness
/// imports nothing above FabricCore, and a second copy of the limits would drift from the theme's.
enum ThemeDriftCheck {
    /// The sample pitch in points.
    static let pitch = 6.0
    /// The inset from each region's edge in points.
    static let inset = 2.0
    /// The class of the field.
    static let fieldClass = "FabricUI.FieldView"
    /// The class of the list wash.
    static let washClass = "FabricUI.ListWashView"

    /// The findings of one render against `theme`'s limits: in each region, one for the first pixel that adds a reason
    /// not yet reported there.
    static func findings(in sidecar: RenderSidecar, pixels: RenderPixels, theme: FabricTheme = .aubergine) -> [DesignFinding] {
        let mode: DriftMode = sidecar.render.appearance == .dark ? .dark : .light
        let drawing = sidecar.views.filter { $0.visibility == .shown && draws($0) }
        var findings: [DesignFinding] = []
        for view in sidecar.views where view.visibility == .shown {
            guard let region = region(of: view), let limit = theme.driftLimits.limit(region, mode) else {
                continue
            }
            var reported: Set<DriftReason> = []
            for point in samples(in: view.frame) where topmost(at: point, among: drawing)?.id == view.id {
                guard let colour = pixels.colour(x: Int(point.x * Double(pixels.scale)), y: Int(point.y * Double(pixels.scale))) else {
                    continue
                }
                let value = SRGBValue(red: colour.red, green: colour.green, blue: colour.blue)
                guard case .rejected(let reasons) = limit.judge(value), !reasons.allSatisfy(reported.contains) else {
                    continue
                }
                reported.formUnion(reasons)
                findings.append(
                    DesignFinding(
                        audit: .themeDrift, render: sidecar.render, view: view.id,
                        problem: .themeDrift(region: region.rawValue, colour: colour, reasons: reasons.map(\.rawValue))))
            }
        }
        return findings
    }

    /// The drift region `view` is, or `nil`.
    private static func region(of view: SidecarView) -> DriftRegion? {
        if view.className == fieldClass || view.region == .field {
            return .field
        }
        if view.className == washClass || view.region == .listPane {
            return .listPane
        }
        return nil
    }

    /// Whether `view` draws anything that would cover what lies under it.
    private static func draws(_ view: SidecarView) -> Bool {
        region(of: view) != nil || view.glass != .notGlass || !view.textRuns.isEmpty || !view.symbols.isEmpty
            || view.colours.contains { $0.colour.alpha > 0.01 } || view.control != .notAControl
    }

    /// The last (topmost) view of `views` whose frame holds `point`.
    private static func topmost(at point: SamplePoint, among views: [SidecarView]) -> SidecarView? {
        views.last { view in
            point.x >= view.frame.x && point.x < view.frame.maxX && point.y >= view.frame.y && point.y < view.frame.maxY
        }
    }

    /// The grid points inside `frame`, inset.
    private static func samples(in frame: DesignRect) -> [SamplePoint] {
        var points: [SamplePoint] = []
        var y = frame.y + inset
        while y < frame.maxY - inset {
            var x = frame.x + inset
            while x < frame.maxX - inset {
                points.append(SamplePoint(x: x, y: y))
                x += pitch
            }
            y += pitch
        }
        return points
    }
}

/// One sample position in window points, top-left origin.
struct SamplePoint {
    /// Points from the left.
    let x: Double
    /// Points from the top.
    let y: Double
}
