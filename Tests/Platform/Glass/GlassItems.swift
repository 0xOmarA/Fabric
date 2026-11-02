import CoreGraphics
import Foundation

/// The nine items of DESIGN.md 2.9.11 and the probes' measures, read from a capture and the shell's facts.
enum GlassItems {
    /// How far a captured pixel may be from a colour and still count as it (CIE76).
    static let sameColour = 4.0

    /// The ranges of window points along the band (y 20, from x 70) where the capture is not the field: the toolbar's
    /// platters (Show Sidebar, Back and Forward). Runs closer than 2 pt merge; runs shorter than 8 pt are not platters.
    static func bandPlatters(_ capture: GlassCapture, _ facts: ShellFacts) -> [ClosedRange<Int>] {
        let expected = facts.bandRow
        let search = facts.frame("searchField")
        var runs: [ClosedRange<Int>] = []
        var start: Int?
        for (index, colour) in expected.enumerated() where index >= 10 {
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

    /// Item 3: the card's bottom trailing corner measures 12 ± 1 pt: along the corner's diagonal the field runs
    /// r(1 − 1/√2) in before the card starts.
    static func corners(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        guard let card = facts.frame("card"), let cardColour = facts.colour("cardColour") else {
            return [GlassVerdict(item: 3, state: state, outcome: .failed, detail: "no card frame")]
        }
        let radius = cornerRadius(capture, corner: CGPoint(x: card.maxX, y: card.maxY), inward: CGPoint(x: -1, y: -1)) { colour in
            colour.deltaE(to: cardColour) < sameColour
        }
        return [GlassVerdict(item: 3, state: state, outcome: abs(radius - 12) <= 1 ? .passed : .failed, detail: "bottom trailing radius \(rounded(radius)) pt")]
    }

    /// The radius of a rounded corner at `corner`, measured along the diagonal going `inward` (±1, ±1): the distance
    /// to the first point where `inside` holds is r(1 − 1/√2).
    static func cornerRadius(_ capture: GlassCapture, corner: CGPoint, inward: CGPoint, inside: (GlassColour) -> Bool) -> Double {
        var inset = 0.0
        while inset < 30 {
            let point = CGPoint(x: corner.x + inward.x * (inset + 0.25), y: corner.y + inward.y * (inset + 0.25))
            if inside(capture.colour(at: point)) {
                break
            }
            inset += 0.25
        }
        return inset / (1 - 1 / 2.squareRoot())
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

    /// Item 5: the facepile and actions capsules, and the two jump pills, show card between them.
    static func grouping(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        guard let card = facts.colour("cardColour"), let a = facts.frame("header.facepile"), let b = facts.frame("header.actions"),
            let c = facts.frame("pills.first"), let d = facts.frame("pills.second")
        else {
            return [GlassVerdict(item: 5, state: state, outcome: .failed, detail: "no capsule frames")]
        }
        let header = capture.colour(at: CGPoint(x: (a.maxX + b.minX) / 2, y: a.midY)).deltaE(to: card)
        let pills = capture.colour(at: CGPoint(x: (c.maxX + d.minX) / 2, y: c.midY)).deltaE(to: card)
        return [
            GlassVerdict(
                item: 5, state: state, outcome: header <= 2 && pills <= 2 ? .passed : .failed, detail: "gap ΔE header \(rounded(header)), pills \(rounded(pills))")
        ]
    }

    /// Item 6, Reduce Transparency: the system's opaque glass on the toolbar, the header capsules and the composer:
    /// each region is one even colour (samples within ΔE 3 of each other) and differs from the same region at rest.
    static func opaqueForm(_ capture: GlassCapture, _ facts: ShellFacts, rest: GlassCapture, state: String) -> [GlassVerdict] {
        let regions = glassRegions(capture, facts)
        guard regions.count == 4 else {
            return [GlassVerdict(item: 6, state: state, outcome: .failed, detail: "found \(regions.count) of 4 glass regions")]
        }
        var details: [String] = []
        var held = true
        for (name, rect) in regions {
            let now = capture.samples(in: rect, inset: 3), before = rest.samples(in: rect, inset: 3)
            let spread = now.flatMap { a in now.map { a.deltaE(to: $0) } }.max() ?? .infinity
            let shift = zip(now, before).map { $0.deltaE(to: $1) }.max() ?? 0
            held = held && spread <= 3 && shift >= 1
            details.append("\(name) spread \(rounded(spread)), shift from rest \(rounded(shift))")
        }
        return [GlassVerdict(item: 6, state: state, outcome: held ? .passed : .failed, detail: details.joined(separator: "; "))]
    }

    /// Item 6, Increase Contrast: the glass of the header capsules and the composer carries a border: along the top
    /// edge, within 1.5 pt of it, a pixel differs from the region's middle by ΔE 8 or more.
    static func bordered(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        let regions = glassRegions(capture, facts).filter { $0.name != "toolbar" }
        guard regions.count == 3 else {
            return [GlassVerdict(item: 6, state: state, outcome: .failed, detail: "found \(regions.count) of 3 glass regions")]
        }
        var details: [String] = []
        var held = true
        for (name, rect) in regions {
            let middle = capture.colour(at: CGPoint(x: rect.midX + rect.width / 4, y: rect.midY))
            let edge = stride(from: rect.minY, through: rect.minY + 1.5, by: 0.25).flatMap { y in
                stride(from: rect.midX, through: rect.midX + rect.width / 4, by: 2).map { x in capture.colour(at: CGPoint(x: x, y: y)).deltaE(to: middle) }
            }.max() ?? 0
            held = held && edge >= 8
            details.append("\(name) edge ΔE \(rounded(edge)) from its middle")
        }
        return [GlassVerdict(item: 6, state: state, outcome: held ? .passed : .failed, detail: details.joined(separator: "; "))]
    }

    /// The glass regions item 6 reads: Show Sidebar's platter, the two header capsules and the composer's glass.
    private static func glassRegions(_ capture: GlassCapture, _ facts: ShellFacts) -> [(name: String, rect: CGRect)] {
        var regions: [(name: String, rect: CGRect)] = []
        if let platter = bandPlatters(capture, facts).first {
            regions.append(("toolbar", CGRect(x: Double(platter.lowerBound), y: 8, width: Double(platter.count), height: 24)))
        }
        for key in ["header.facepile", "header.actions", "composerGlass"] {
            if let frame = facts.frame(key) {
                let rect = key == "composerGlass" ? CGRect(x: frame.maxX - 220, y: frame.minY, width: 180, height: frame.height) : frame
                regions.append((key, rect))
            }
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

    /// Item 8: traffic lights centred 20 pt from the top at x 20, 40 and 60 within 1 pt, clear of the account tile; in
    /// full screen the toolbar and the lights hide, and only the clearance is measured.
    static func trafficLights(_ facts: ShellFacts, state: String) -> [GlassVerdict] {
        let lights = (0..<3).compactMap { facts.frame("trafficLight.\($0)") }
        let account = facts.frame("accountTile") ?? .zero
        let centred = lights.count == 3 && zip(lights, [20.0, 40, 60]).allSatisfy { abs($0.midX - $1) <= 1 && abs($0.midY - 20) <= 1 }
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
        return corners.map { corner, inward in
            cornerRadius(capture, corner: corner, inward: inward) { $0.deltaE(to: backdrop) > 10 }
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
