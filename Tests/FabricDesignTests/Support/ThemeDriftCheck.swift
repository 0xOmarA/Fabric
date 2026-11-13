import FabricTestHarness
import FabricUI
import Foundation

/// DESIGN.md 5.5 `ThemeDriftCheck` over one render (2.6.13, 2.9.4): every sampled pixel of the field, the list pane and
/// the selected row, in OKLCH, has lightness and chroma at or under its region's ceilings and, when its chroma is at or
/// above the floor, a hue inside the band. Samples come from the regions the sidecar names (the field's `FieldView`,
/// the list pane's `ListWashView` or a view naming `list-pane`, and the table row the sidecar records as selected inside
/// the list pane), inset 2 pt, on a 6 pt grid, at points where the region's own view is the topmost view that draws
/// anything: text, symbols, marks, avatars, rail tiles, cards and glass drawn over it are excluded that way. A selected
/// row may draw its pill through a fill view of its own (a plain subview that spans the row and draws only a colour);
/// such a view stands for the row, so a selection drawn on top of the row is judged rather than skipped. The pixels are
/// the plain pass (5.4 step 5).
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
        let frames = drawing.indices.map { DrawnFrame(drawing[$0].frame, index: $0) }
        var findings: [DesignFinding] = []
        let byID = Dictionary(uniqueKeysWithValues: sidecar.views.map { ($0.id, $0) })
        for view in sidecar.views where view.visibility == .shown {
            guard let region = region(of: view, views: byID), let limit = theme.driftLimits.limit(region, mode) else {
                continue
            }
            var reported: Set<DriftReason> = []
            for point in samples(in: view.frame, over: frames)
            where point.topmost.map({ stands(for: view, drawing[$0], region: region, views: byID) }) == true {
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

    /// The drift region `view` is, or `nil`: the field, the list pane, or the selected row of a table inside the list
    /// pane.
    private static func region(of view: SidecarView, views: [Int: SidecarView]) -> DriftRegion? {
        if view.className == fieldClass || view.region == .field {
            return .field
        }
        if view.className == washClass || view.region == .listPane {
            return .listPane
        }
        if view.row == .selected, ancestors(of: view, views: views).contains(where: { $0.className == washClass || $0.region == .listPane }) {
            return .selectedRow
        }
        return nil
    }

    /// Whether the topmost drawing view `top` at a sample point stands for `view`'s region there: `view` itself, or, for
    /// the selected row, the row's own fill view.
    private static func stands(for view: SidecarView, _ top: SidecarView, region: DriftRegion, views: [Int: SidecarView]) -> Bool {
        if top.id == view.id {
            return true
        }
        guard region == .selectedRow, ancestors(of: top, views: views).contains(where: { $0.id == view.id }) else {
            return false
        }
        return isFill(top, spanning: view)
    }

    /// Whether `candidate` only paints a colour over most of `row` (the selection pill): no text, symbol, glass or
    /// control, and at least half the row's area, so an avatar or a mark inside the row never stands for its fill.
    private static func isFill(_ candidate: SidecarView, spanning row: SidecarView) -> Bool {
        let plain = candidate.textRuns.isEmpty && candidate.symbols.isEmpty && candidate.glass == .notGlass && candidate.control == .notAControl
        let area = candidate.frame.width * candidate.frame.height
        return plain && area * 2 >= row.frame.width * row.frame.height
    }

    /// The ancestors of `view`, nearest first.
    private static func ancestors(of view: SidecarView, views: [Int: SidecarView]) -> [SidecarView] {
        var found: [SidecarView] = []
        var next = view.parent.flatMap { views[$0] }
        while let ancestor = next {
            found.append(ancestor)
            next = ancestor.parent.flatMap { views[$0] }
        }
        return found
    }

    /// Whether `view` draws anything that would cover what lies under it.
    private static func draws(_ view: SidecarView) -> Bool {
        view.className == fieldClass || view.className == washClass || view.region == .field || view.region == .listPane || view.row == .selected
            || view.glass != .notGlass || !view.textRuns.isEmpty || !view.symbols.isEmpty
            || view.colours.contains { $0.colour.alpha > 0.01 } || view.control != .notAControl
    }

    /// The grid points inside `frame`, inset, each with the topmost drawing view whose frame holds it: the last of
    /// `frames` (the drawing views in order) to hold it, looked for among the frames that span the point's row.
    private static func samples(in frame: DesignRect, over frames: [DrawnFrame]) -> [SamplePoint] {
        var points: [SamplePoint] = []
        var y = frame.y + inset
        while y < frame.maxY - inset {
            let row = frames.filter { y >= $0.minY && y < $0.maxY }
            var x = frame.x + inset
            while x < frame.maxX - inset {
                points.append(SamplePoint(x: x, y: y, topmost: row.last { x >= $0.minX && x < $0.maxX }?.index))
                x += pitch
            }
            y += pitch
        }
        return points
    }
}

/// One sample position in window points, top-left origin, with the topmost drawing view there.
struct SamplePoint {
    /// Points from the left.
    let x: Double
    /// Points from the top.
    let y: Double
    /// The index, among the drawing views, of the last one whose frame holds the point; `nil` when none does.
    let topmost: Int?
}

/// A drawing view's frame edges, read once: the sample grid compares thousands of points with every frame.
struct DrawnFrame {
    /// The left edge.
    let minX: Double
    /// The top edge.
    let minY: Double
    /// The right edge.
    let maxX: Double
    /// The bottom edge.
    let maxY: Double
    /// The view's index among the drawing views.
    let index: Int

    /// The edges of `frame`, the drawing view at `index`.
    init(_ frame: DesignRect, index: Int) {
        minX = frame.x
        minY = frame.y
        maxX = frame.maxX
        maxY = frame.maxY
        self.index = index
    }
}
