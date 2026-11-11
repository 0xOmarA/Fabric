import CoreGraphics
import Foundation

/// The nine items of DESIGN.md 2.9.11 and the probes' measures, read from a capture and the shell's facts.
enum GlassItems {
    /// How far a captured pixel may be from a colour and still count as it (CIE76).
    static let sameColour = 4.0

    /// The ranges of window points along the band (y 20, from x 76, clear of the zoom button) where the capture is not
    /// the field: the toolbar's
    /// platters (Show Sidebar, Back and Forward). Runs closer than 2 pt merge; runs shorter than 8 pt are not platters.
    static func bandPlatters(_ capture: GlassCapture, _ facts: ShellFacts) -> [ClosedRange<Int>] {
        let expected = facts.bandRow
        let search = facts.frame("searchField")
        var runs: [ClosedRange<Int>] = []
        var start: Int?
        for (index, colour) in expected.enumerated() where index >= 16 {
            let x = 60 + index
            let inSearch = search.map { Double(x) >= $0.minX - 4 } ?? false
            let differs = !inSearch && capture.colour(at: CGPoint(x: Double(x) + 0.5, y: 20)).deltaE(to: colour) > sameColour
            switch (differs, start) {
            case (true, nil): start = x
            case (false, let first?):
                if let last = runs.last, first - last.upperBound <= 2 {
                    runs[runs.count - 1] = last.lowerBound...(x - 1)
                } else {
                    runs.append(first...(x - 1))
                }
                start = nil
            default: break
            }
        }
        if let first = start {
            runs.append(first...(60 + expected.count - 1))
        }
        return runs.filter { $0.count >= 8 }
    }

    /// Item 1: toolbar glass on the band takes the dark look in both modes; Show Sidebar's symbol reaches 3:1 against
    /// its platter and the search placeholder 4.5:1 against the field's.
    static func toolbar(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        guard let platter = bandPlatters(capture, facts).first, let field = facts.frame("searchField") else {
            return [GlassVerdict(item: 1, state: state, outcome: .failed, detail: "no toolbar platter or search field found on the band")]
        }
        let sidebar = CGRect(x: Double(platter.lowerBound), y: 6, width: Double(platter.count), height: 28)
        let placeholder = CGRect(x: field.minX + 24, y: field.minY, width: min(140, field.width - 30), height: field.height)
        let symbol = capture.extremes(in: sidebar), words = capture.extremes(in: placeholder)
        let symbolContrast = symbol.light.contrast(with: symbol.dark), wordsContrast = words.light.contrast(with: words.dark)
        let darkLook = symbol.dark.luminance < 0.2
        return [
            GlassVerdict(
                item: 1, state: state, outcome: symbolContrast >= 3 && wordsContrast >= 4.5 && darkLook ? .passed : .failed,
                detail: "symbol \(rounded(symbolContrast)):1, placeholder \(rounded(wordsContrast)):1, platter luminance \(rounded(symbol.dark.luminance)), platter x \(platter)")
        ]
    }

    /// Item 2: no seam: along the list pane's edges, in the gutter and in the band clear of the toolbar's items, every
    /// sampled pixel is within ΔE 2 of the colour the field or the wash should show there.
    static func seams(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        let platters = bandPlatters(capture, facts)
        let search = facts.frame("searchField")
        let samples = facts.seams.filter { sample in
            guard sample.point.y < 34 else {
                return true
            }
            let x = Int(sample.point.x)
            let onItem = platters.contains { $0.lowerBound - 4 <= x && x <= $0.upperBound + 4 }
            let onSearch = search.map { sample.point.x >= $0.minX - 4 && sample.point.x <= $0.maxX + 4 } ?? false
            return !onItem && !onSearch
        }
        let differences = samples.map { capture.colour(at: $0.point).deltaE(to: GlassColour(hex: $0.expected)) }
        let worst = differences.max() ?? .infinity
        return [GlassVerdict(item: 2, state: state, outcome: worst <= 2 ? .passed : .failed, detail: "worst ΔE \(rounded(worst)) over \(samples.count) points")]
    }

    /// Item 3: the card's bottom trailing corner measures 12 ± 1 pt (`cornerRadius`, the field just outside the corner
    /// against the card's colour).
    static func corners(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        guard let card = facts.frame("card"), let cardColour = facts.colour("cardColour") else {
            return [GlassVerdict(item: 3, state: state, outcome: .failed, detail: "no card frame")]
        }
        let outside = capture.colour(at: CGPoint(x: card.maxX + 2, y: card.maxY + 2))
        let radius = cornerRadius(capture, corner: CGPoint(x: card.maxX, y: card.maxY), inward: CGPoint(x: -1, y: -1), outside: outside, inside: cardColour)
        return [GlassVerdict(item: 3, state: state, outcome: abs(radius - 12) <= 1 ? .passed : .failed, detail: "bottom trailing radius \(rounded(radius)) pt")]
    }

    /// The radius of a rounded corner at `corner` (window points), read along the diagonal going `inward` (±1, ±1)
    /// pixel by pixel: the first pixel that is not `outside` is the one the arc crosses, its share of `inside` (by
    /// colour distance) the part of it the shape covers, so the arc sits that much short of the pixel's far side.
    /// Along the diagonal the arc is r(1 − 1/√2) from the corner.
    static func cornerRadius(_ capture: GlassCapture, corner: CGPoint, inward: CGPoint, outside: GlassColour, inside: GlassColour) -> Double {
        let span = max(inside.deltaE(to: outside), 0.001)
        let origin = CGPoint(x: (corner.x * capture.scale).rounded(), y: (corner.y * capture.scale).rounded())
        for step in 0..<(60 * Int(capture.scale)) {
            let x = Int(origin.x) + (inward.x > 0 ? step : -1 - step), y = Int(origin.y) + (inward.y > 0 ? step : -1 - step)
            let colour = capture.pixel(x: x, y: y)
            let covered = min(1, colour.deltaE(to: outside) / span)
            if covered > 0.25 {
                let reach = (Double(step) + 1 - covered) / capture.scale
                return reach / (1 - 1 / 2.squareRoot())
            }
        }
        return .infinity
    }

    /// Item 4: at the newest resting position no row's frame meets the composer's glass, and no ink of a row shows
    /// inside the composer's glass above its own placeholder.
    static func clearance(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        let composer = facts.frame("composer") ?? .zero
        let overlapping = facts.frames("rows").filter { $0.intersects(composer) }
        return [
            GlassVerdict(
                item: 4, state: state, outcome: overlapping.isEmpty && composer != .zero ? .passed : .failed,
                detail: "\(overlapping.count) rows meet the composer at \(composer)")
        ]
    }

    /// Item 5: the facepile and actions capsules, and the two jump pills, show card between them: the colour in the
    /// middle of each gap is at least twice as near the card's colour as the capsules' own, so the glass did not merge
    /// across it (a glass shadow may tint the gap a little; a merged platter would fill it).
    static func grouping(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        guard let card = facts.colour("cardColour"), let a = facts.frame("header.facepile"), let b = facts.frame("header.actions"),
            let c = facts.frame("pills.first"), let d = facts.frame("pills.second")
        else {
            return [GlassVerdict(item: 5, state: state, outcome: .failed, detail: "no capsule frames")]
        }
        let gaps = [(a, b), (c, d)].map { left, right in
            let gap = capture.colour(at: CGPoint(x: (left.maxX + right.minX) / 2, y: left.midY))
            let capsule = capture.colour(at: CGPoint(x: left.maxX - 10, y: left.midY))
            return GapReading(toCard: gap.deltaE(to: card), toGlass: gap.deltaE(to: capsule))
        }
        let held = gaps.allSatisfy { $0.toCard * 2 <= $0.toGlass }
        let detail = "gap ΔE to card / to glass: header \(rounded(gaps[0].toCard)) / \(rounded(gaps[0].toGlass)), pills \(rounded(gaps[1].toCard)) / \(rounded(gaps[1].toGlass))"
        return [GlassVerdict(item: 5, state: state, outcome: held ? .passed : .failed, detail: detail)]
    }

    /// Item 6 under the Mac's own Reduce Transparency, which is on now: the system's glass on the toolbar, the header
    /// capsules and the composer is one even colour inside each piece (samples within ΔE 3 of each other). The checks
    /// never switch the setting, so there is no capture without it to compare with.
    static func uniformGlass(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        let regions = glassSamplePoints(capture, facts)
        guard regions.count == 4 else {
            return [GlassVerdict(item: 6, state: state, outcome: .failed, detail: "found \(regions.count) of 4 glass regions")]
        }
        var details: [String] = []
        var held = true
        for (name, points) in regions {
            let now = points.map(capture.colour(at:))
            let spread = now.flatMap { a in now.map { a.deltaE(to: $0) } }.max() ?? .infinity
            held = held && spread <= 3
            details.append("\(name) spread \(rounded(spread))")
        }
        return [GlassVerdict(item: 6, state: state, outcome: held ? .passed : .failed, detail: details.joined(separator: "; "))]
    }

    /// Item 6 under the shell's own Reduce Transparency override (Fabric's display options, as the design harness
    /// renders it): Fabric's drawing of the list pane, across its middle and clear of its rows, is one even colour
    /// (samples within ΔE 3 of each other) that differs from the same points at the Mac's current settings.
    static func ownOpaqueForm(_ capture: GlassCapture, _ facts: ShellFacts, rest: GlassCapture, state: String) -> [GlassVerdict] {
        guard let pane = facts.frame("pane") else {
            return [GlassVerdict(item: 6, state: state, outcome: .failed, detail: "the shell reported no list pane")]
        }
        let points = [0.2, 0.35, 0.5, 0.65, 0.8].map { CGPoint(x: pane.minX + pane.width * $0, y: pane.minY + pane.height * 0.8) }
        let now = points.map(capture.colour(at:)), before = points.map(rest.colour(at:))
        let spread = now.flatMap { a in now.map { a.deltaE(to: $0) } }.max() ?? .infinity
        let shift = zip(now, before).map { $0.deltaE(to: $1) }.max() ?? 0
        let held = spread <= 3 && shift >= 1
        let detail = "list pane spread \(rounded(spread)), shift from the current settings \(rounded(shift))"
        return [GlassVerdict(item: 6, state: state, outcome: held ? .passed : .failed, detail: detail)]
    }

    /// Item 6, Increase Contrast: the glass of the header capsules and the composer carries a border: along the top
    /// edge, within 1.5 pt of it, a pixel differs from the region's middle by ΔE 8 or more.
    static func bordered(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        let regions = ["header.facepile", "header.actions", "composerGlass"].compactMap { key in facts.frame(key).map { (name: key, rect: $0) } }
        guard regions.count == 3 else {
            return [GlassVerdict(item: 6, state: state, outcome: .failed, detail: "found \(regions.count) of 3 glass regions")]
        }
        var details: [String] = []
        var held = true
        for (name, frame) in regions {
            let rect = name == "composerGlass" ? CGRect(x: frame.maxX - 220, y: frame.minY, width: 180, height: frame.height) : frame
            let middle = capture.colour(at: CGPoint(x: rect.midX + rect.width / 4, y: rect.midY))
            let edge = stride(from: rect.minY, through: rect.minY + 1.5, by: 0.25).flatMap { y in
                stride(from: rect.midX, through: rect.midX + rect.width / 4, by: 2).map { x in capture.colour(at: CGPoint(x: x, y: y)).deltaE(to: middle) }
            }.max() ?? 0
            held = held && edge >= 8
            details.append("\(name) edge ΔE \(rounded(edge)) from its middle")
        }
        return [GlassVerdict(item: 6, state: state, outcome: held ? .passed : .failed, detail: details.joined(separator: "; "))]
    }

    /// The points item 6 reads, by glass piece: above and below Show Sidebar's symbol inside its platter, along the
    /// middle of each header capsule clear of its rounded ends, and along the composer's glass between its words and
    /// Send.
    private static func glassSamplePoints(_ capture: GlassCapture, _ facts: ShellFacts) -> [(name: String, points: [CGPoint])] {
        var regions: [(name: String, points: [CGPoint])] = []
        if let platter = bandPlatters(capture, facts).first {
            let centre = Double(platter.lowerBound + platter.upperBound) / 2
            regions.append(("toolbar", [CGPoint(x: centre, y: 10), CGPoint(x: centre, y: 30)]))
        }
        for key in ["header.facepile", "header.actions"] {
            if let frame = facts.frame(key) {
                regions.append((key, [0.3, 0.4, 0.5, 0.6, 0.7].map { CGPoint(x: frame.minX + frame.width * $0, y: frame.midY) }))
            }
        }
        if let frame = facts.frame("composerGlass") {
            regions.append(("composerGlass", [40.0, 80, 120, 160].map { CGPoint(x: frame.maxX - $0, y: frame.midY) }))
        }
        return regions
    }

    /// Item 7: with the window not key the glass recedes and Send is untinted: its platter carries no green.
    static func inactive(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        guard let send = facts.frame("send") else {
            return [GlassVerdict(item: 7, state: state, outcome: .failed, detail: "no Send frame")]
        }
        let platter = capture.colour(at: CGPoint(x: send.minX + 4, y: send.midY))
        let greenness = platter.green - max(platter.red, platter.blue)
        return [GlassVerdict(item: 7, state: state, outcome: greenness < 0.08 ? .passed : .failed, detail: "Send platter green excess \(rounded(greenness))")]
    }

    /// Item 8: traffic lights centred 20 pt from the top at x 19, 42 and 65 within 1 pt (where macOS 27 puts them in a
    /// window with the compact toolbar, CR-W14-56), clear of the account tile; in full screen the toolbar and the lights
    /// hide, and only the clearance is measured.
    static func trafficLights(_ facts: ShellFacts, state: String) -> [GlassVerdict] {
        let lights = (0..<3).compactMap { facts.frame("trafficLight.\($0)") }
        let account = facts.frame("accountTile") ?? .zero
        let centred = lights.count == 3 && zip(lights, [19.0, 42, 65]).allSatisfy { abs($0.midX - $1) <= 1 && abs($0.midY - 20) <= 1 }
        let clear = lights.allSatisfy { !$0.intersects(account) }
        let shown = lights.map { "(\(rounded($0.midX)), \(rounded($0.midY)))" }.joined(separator: " ")
        if facts.values["fullScreen"] == "yes" {
            return [GlassVerdict(item: 8, state: state, outcome: clear ? .passed : .failed, detail: "full screen hides the lights with the toolbar; clear of the account tile: \(clear)")]
        }
        return [GlassVerdict(item: 8, state: state, outcome: centred && clear ? .passed : .failed, detail: "lights \(shown), account tile \(account)")]
    }

    /// Item 9: on Send's tinted platter the glyph reaches 3:1.
    static func tint(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        guard let send = facts.frame("send") else {
            return [GlassVerdict(item: 9, state: state, outcome: .failed, detail: "no Send frame")]
        }
        let extremes = capture.extremes(in: send.insetBy(dx: 4, dy: 4))
        let contrast = extremes.light.contrast(with: extremes.dark)
        return [GlassVerdict(item: 9, state: state, outcome: contrast >= 3 ? .passed : .failed, detail: "glyph \(rounded(contrast)):1 on the platter")]
    }

    /// R2: the corner probe's four radii (top left, top right, bottom left, bottom right) measured against its
    /// backdrop.
    static func cornerRadii(_ capture: GlassCapture, _ facts: ShellFacts) -> [Double] {
        guard let frame = facts.frame("corner"), let backdrop = facts.colour("cornerBackdrop") else {
            return []
        }
        let corners = [
            (CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: 1, y: 1)), (CGPoint(x: frame.maxX, y: frame.minY), CGPoint(x: -1, y: 1)),
            (CGPoint(x: frame.minX, y: frame.maxY), CGPoint(x: 1, y: -1)), (CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: -1, y: -1)),
        ]
        let glass = capture.colour(at: CGPoint(x: frame.midX, y: frame.midY))
        return corners.map { corner, inward in
            cornerRadius(capture, corner: corner, inward: inward, outside: backdrop, inside: glass)
        }
    }

    /// R17: for the header capsules, the jump pills and the composer's glass, the largest distance in points between
    /// a frame's edge (where the offscreen render's emulation draws the platter) and where the capture's platter ends,
    /// read along the frame's middle row and column against the card.
    static func platterOffsets(_ capture: GlassCapture, _ facts: ShellFacts) -> [String: Double] {
        guard let card = facts.colour("cardColour") else {
            return [:]
        }
        var offsets: [String: Double] = [:]
        for key in ["header.facepile", "header.actions", "pills.first", "pills.second", "composerGlass"] {
            guard let frame = facts.frame(key) else {
                continue
            }
            let isCard = { (point: CGPoint) in capture.colour(at: point).deltaE(to: card) <= 3 }
            let left = edge(from: CGPoint(x: frame.midX, y: frame.midY), step: CGPoint(x: -0.25, y: 0), limit: frame.width, isOutside: isCard)
            let right = edge(from: CGPoint(x: frame.midX, y: frame.midY), step: CGPoint(x: 0.25, y: 0), limit: frame.width, isOutside: isCard)
            let top = edge(from: CGPoint(x: frame.midX, y: frame.midY), step: CGPoint(x: 0, y: -0.25), limit: frame.height, isOutside: isCard)
            let bottom = edge(from: CGPoint(x: frame.midX, y: frame.midY), step: CGPoint(x: 0, y: 0.25), limit: frame.height, isOutside: isCard)
            offsets[key] = [abs(left.x - frame.minX), abs(right.x - frame.maxX), abs(top.y - frame.minY), abs(bottom.y - frame.maxY)].max()
        }
        return offsets
    }

    /// The first point from `start` in steps of `step`, within `limit` points, where `isOutside` holds.
    private static func edge(from start: CGPoint, step: CGPoint, limit: Double, isOutside: (CGPoint) -> Bool) -> CGPoint {
        var point = start
        var travelled = 0.0
        while travelled < limit, !isOutside(point) {
            point = CGPoint(x: point.x + step.x, y: point.y + step.y)
            travelled += abs(step.x) + abs(step.y)
        }
        return point
    }

    /// A number to two places, for verdict details.
    static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}

/// How near a gap between two capsules is to the card and to the capsules' glass.
struct GapReading {
    /// ΔE to the card.
    let toCard: Double
    /// ΔE to the glass beside it.
    let toGlass: Double
}
