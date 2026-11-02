import AppKit
import Foundation
import Testing

extension PlatformChecks {
    /// `GlassScreenCheck` on W14.16's probe shell (DESIGN.md 2.9.11, 4.2): the shell shown on the real screen, captured
    /// by `FabricTestDriver` with ScreenCaptureKit, and each item written with its numbers to the run's verdict file.
    /// 2.9.12's rule reads items 2, 3 and 8 for `ShellLayout.floatingAllowed`.
    ///
    /// The check reads the driver's status first: with the screen locked, or Screen Recording or Accessibility not
    /// granted, it stops at once with the exact instruction and captures nothing; it never waits for a grant.
    @Suite struct GlassShell {
        /// The nine items in light and dark (and the inactive window, the sidebar toggled and full screen where an item
        /// names them), each a verdict with its numbers in `<run>/glass/verdicts.json`.
        @Test func glassScreenCheckOnTheProbeShell() async throws {
            // Arrange
            let driver = try TestDriver.connect()
            let status = try driver.currentStatus()
            try #require(status.screen == .unlocked, "screen locked: \(status.screen)")
            try #require(status.screenRecording == .granted, "\(status.screenRecordingInstruction)")
            try #require(status.accessibility == .granted, "\(status.instruction)")
            let bundle = try ScratchBundle.assemble(backend: .platformCalls)
            defer { bundle.tearDown() }
            let shell = try await GlassProbeShell.open(bundle)
            defer { shell.quit() }
            let folder = try Repository.runFolder(named: "glass")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var verdicts: [GlassVerdict] = []

            // Act
            for appearance in ["light", "dark"] {
                let facts = try await shell.perform("appearance", argument: appearance)
                let capture = try GlassCapture.take(facts, by: driver, into: folder, named: "shell-\(appearance)")
                verdicts += GlassItems.toolbar(capture, facts, appearance: appearance)
                verdicts += GlassItems.seams(capture, facts, state: "\(appearance) at rest")
                verdicts += GlassItems.corners(capture, facts, state: "\(appearance) at rest")
                verdicts += GlassItems.clearance(facts, appearance: appearance)
                verdicts += GlassItems.grouping(capture, facts, appearance: appearance)
                verdicts += GlassItems.trafficLights(facts, state: "\(appearance) at rest")
                verdicts += GlassItems.tint(capture, facts, appearance: appearance)
                let inactive = try await shell.perform("notKey", argument: nil)
                let inactiveCapture = try GlassCapture.take(inactive, by: driver, into: folder, named: "shell-\(appearance)-inactive")
                verdicts += GlassItems.inactive(inactiveCapture, inactive, appearance: appearance)
                _ = try await shell.perform("key", argument: nil)
            }
            let toggled = try await shell.perform("sidebar", argument: nil)
            verdicts += GlassItems.seams(try GlassCapture.take(toggled, by: driver, into: folder, named: "shell-sidebar"), toggled, state: "sidebar toggled")
            verdicts += GlassItems.trafficLights(toggled, state: "sidebar toggled")
            _ = try await shell.perform("sidebar", argument: nil)
            let full = try await shell.perform("fullScreen", argument: nil)
            verdicts += GlassItems.corners(try GlassCapture.take(full, by: driver, into: folder, named: "shell-full-screen"), full, state: "full screen")
            verdicts += GlassItems.trafficLights(full, state: "full screen")
            _ = try await shell.perform("fullScreen", argument: nil)
            verdicts += GlassItems.notRunHere
            try GlassVerdict.write(verdicts, to: folder.appending(path: "verdicts.json"))

            // Assert
            let failed = verdicts.filter { $0.outcome == .failed }
            #expect(failed.isEmpty, "\(failed.map(\.summary))")
            #expect(Set(verdicts.map(\.item)) == Set(1...9))
        }
    }
}

/// One item's verdict with its numbers.
struct GlassVerdict: Codable, Equatable {
    /// The outcome.
    enum Outcome: String, Codable {
        /// The item held.
        case passed
        /// The item failed; 2.9.12 says what that changes.
        case failed
        /// This run did not measure the item; `detail` says why and what does.
        case notRun
    }

    /// The item of 2.9.11, 1 to 9.
    let item: Int
    /// The state measured ("light at rest", "full screen").
    let state: String
    /// The outcome.
    let outcome: Outcome
    /// The numbers.
    let detail: String

    /// One line for a failure message.
    var summary: String {
        "item \(item) \(state): \(outcome.rawValue) \(detail)"
    }

    /// Writes the verdicts as JSON.
    static func write(_ verdicts: [GlassVerdict], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(verdicts).write(to: url)
    }
}

/// The probe shell running in the scratch bundle, reached over its glass channel.
struct GlassProbeShell {
    /// The bundle.
    let bundle: ScratchBundle

    /// Starts the shell (`--platform-probe=glass-shell`) and waits for its window to be visible: the probe records
    /// `glassShellShown` when the window's occlusion state holds `.visible`.
    static func open(_ bundle: ScratchBundle) async throws(PlatformCheckError) -> GlassProbeShell {
        try Processes.tool("/usr/bin/open", ["-n", bundle.app.path(percentEncoded: false), "--args", "--platform-probe=glass-shell"])
        _ = try await bundle.awaitRecord("the glass shell's window", timeout: .seconds(30)) { $0.kind == .glassShellShown }
        return GlassProbeShell(bundle: bundle)
    }

    /// Performs `command` and returns the facts the shell records after it.
    func perform(_ command: String, argument: String?) async throws(PlatformCheckError) -> ShellFacts {
        let token = UUID().uuidString
        var info = ["command": command, "token": token]
        info["argument"] = argument
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(ScratchBundle.identifier).probe.glass"), object: nil, userInfo: info, deliverImmediately: true)
        let record = try await bundle.awaitRecord("the glass shell's \(command)", timeout: .seconds(20)) {
            $0.kind == .glassShellChanged && $0.token == token
        }
        return ShellFacts(values: record.values)
    }

    /// Asks the shell to quit.
    func quit() {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(ScratchBundle.identifier).probe.glass"), object: nil, userInfo: ["command": "quit", "token": "quit"],
            deliverImmediately: true)
    }
}

/// The facts the shell records: frames in window points from the top leading corner, and the expected seam colours.
struct ShellFacts {
    /// The record's values.
    let values: [String: String]

    /// A recorded frame.
    func frame(_ key: String) -> CGRect? {
        guard let parts = values[key]?.split(separator: ",").compactMap({ Double($0) }), parts.count == 4 else {
            return nil
        }
        return CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    }

    /// The recorded frames under `key`, `;`-separated.
    func frames(_ key: String) -> [CGRect] {
        (values[key] ?? "").split(separator: ";").compactMap { part in
            let numbers = part.split(separator: ",").compactMap { Double($0) }
            return numbers.count == 4 ? CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]) : nil
        }
    }

    /// The seam samples: a point and the colour the field or the wash should show there.
    var seams: [SeamSample] {
        (values["seams"] ?? "").split(separator: ";").compactMap { part in
            let fields = part.split(separator: ",")
            guard fields.count == 3, let x = Double(fields[0]), let y = Double(fields[1]), let hex = UInt32(fields[2], radix: 16) else {
                return nil
            }
            return SeamSample(point: CGPoint(x: x, y: y), expected: hex)
        }
    }

    /// The window number.
    var windowNumber: Int {
        Int(values["windowNumber"] ?? "") ?? 0
    }
}

/// One capture of the shell's window.
struct GlassCapture {
    /// The pixels.
    let image: NSBitmapImageRep
    /// Pixels per point.
    let scale: Double

    /// Captures the shell's window through the driver into `folder/<name>.png`.
    static func take(_ facts: ShellFacts, by driver: TestDriver, into folder: URL, named name: String) throws -> GlassCapture {
        let path = folder.appending(path: name + ".png").path(percentEncoded: false)
        let result = try driver.send(.capture(windowNumber: facts.windowNumber, path: path))
        guard case .captured(let report) = result, let image = NSBitmapImageRep(data: try Data(contentsOf: URL(filePath: report.path))) else {
            throw PlatformCheckError.processFailed("capture of window \(facts.windowNumber): \(result)")
        }
        return GlassCapture(image: image.converting(to: .sRGB, renderingIntent: .default) ?? image, scale: report.scale)
    }

    /// The sRGB colour at a window point (top leading origin).
    func colour(at point: CGPoint) -> GlassColour {
        let colour = image.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB) ?? .clear
        return GlassColour(red: Double(colour.redComponent), green: Double(colour.greenComponent), blue: Double(colour.blueComponent))
    }

    /// The darkest and lightest colours inside `rect`.
    func extremes(in rect: CGRect) -> ColourExtremes {
        var dark = GlassColour(red: 1, green: 1, blue: 1), light = GlassColour(red: 0, green: 0, blue: 0)
        for y in stride(from: rect.minY + 1, to: rect.maxY - 1, by: 0.5) {
            for x in stride(from: rect.minX + 1, to: rect.maxX - 1, by: 0.5) {
                let colour = colour(at: CGPoint(x: x, y: y))
                if colour.luminance < dark.luminance { dark = colour }
                if colour.luminance > light.luminance { light = colour }
            }
        }
        return ColourExtremes(dark: dark, light: light)
    }
}

/// The darkest and lightest colours of a region.
struct ColourExtremes {
    /// The darkest.
    let dark: GlassColour
    /// The lightest.
    let light: GlassColour
}

/// A seam sample: a window point and the colour the field or the wash should show there.
struct SeamSample {
    /// The point, from the window's top leading corner.
    let point: CGPoint
    /// The expected colour, `0xRRGGBB`.
    let expected: UInt32
}

/// An sRGB colour with WCAG luminance, contrast and CIE76 difference.
struct GlassColour {
    /// Red, 0 to 1.
    let red: Double
    /// Green, 0 to 1.
    let green: Double
    /// Blue, 0 to 1.
    let blue: Double

    /// The colour of `0xRRGGBB`.
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    /// A colour from components.
    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// WCAG relative luminance.
    var luminance: Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast with `other`.
    func contrast(with other: GlassColour) -> Double {
        (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05)
    }

    /// CIE76 ΔE with `other`.
    func deltaE(to other: GlassColour) -> Double {
        let a = lab, b = other.lab
        return ((a.0 - b.0) * (a.0 - b.0) + (a.1 - b.1) * (a.1 - b.1) + (a.2 - b.2) * (a.2 - b.2)).squareRoot()
    }

    /// CIELAB, D65.
    private var lab: (Double, Double, Double) {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let r = linear(red), g = linear(green), b = linear(blue)
        let x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047, y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
        func f(_ v: Double) -> Double { v > 0.008856 ? pow(v, 1.0 / 3.0) : 7.787 * v + 16.0 / 116.0 }
        return (116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }
}

/// The nine items of 2.9.11 measured on a capture and the shell's facts.
enum GlassItems {
    /// Item 1: toolbar glass on the band takes the dark look in both modes; symbols reach 3:1 and the search
    /// placeholder 4.5:1 against their platters.
    static func toolbar(_ capture: GlassCapture, _ facts: ShellFacts, appearance: String) -> [GlassVerdict] {
        let width = Double(facts.values["width"] ?? "") ?? 1440
        let field = CGRect(x: width * 0.31 + 20, y: 6, width: 120, height: 28)
        let sidebar = CGRect(x: 84, y: 6, width: 28, height: 28)
        let symbol = capture.extremes(in: sidebar), placeholder = capture.extremes(in: field)
        let symbolContrast = symbol.light.contrast(with: symbol.dark), placeholderContrast = placeholder.light.contrast(with: placeholder.dark)
        let darkLook = symbol.dark.luminance < 0.2
        return [
            GlassVerdict(
                item: 1, state: appearance, outcome: symbolContrast >= 3 && placeholderContrast >= 4.5 && darkLook ? .passed : .failed,
                detail: "symbol \(symbolContrast):1, placeholder \(placeholderContrast):1, platter luminance \(symbol.dark.luminance)")
        ]
    }

    /// Item 2: no seam: along the list pane's edges, in the gutter and in the band every pixel is within ΔE 2 of the
    /// colour the field or the wash should show there.
    static func seams(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        let worst = facts.seams.map { capture.colour(at: $0.point).deltaE(to: GlassColour(hex: $0.expected)) }.max() ?? .infinity
        return [GlassVerdict(item: 2, state: state, outcome: worst <= 2 ? .passed : .failed, detail: "worst ΔE \(worst) over \(facts.seams.count) points")]
    }

    /// Item 3: the card's bottom trailing corner measures 12 ± 1 pt: along the corner's diagonal the field runs
    /// r(√2 − 1) in before the card starts.
    static func corners(_ capture: GlassCapture, _ facts: ShellFacts, state: String) -> [GlassVerdict] {
        guard let card = facts.frame("card"), let cardHex = UInt32(facts.values["cardColour"] ?? "", radix: 16) else {
            return [GlassVerdict(item: 3, state: state, outcome: .failed, detail: "no card frame")]
        }
        let cardColour = GlassColour(hex: cardHex)
        var inset = 0.0
        while inset < 12 {
            let point = CGPoint(x: card.maxX - 0.5 - inset, y: card.maxY - 0.5 - inset)
            if capture.colour(at: point).deltaE(to: cardColour) < 4 {
                break
            }
            inset += 0.25
        }
        let radius = inset / (2.squareRoot() - 1)
        return [GlassVerdict(item: 3, state: state, outcome: abs(radius - 12) <= 1 ? .passed : .failed, detail: "bottom trailing radius \(radius) pt")]
    }

    /// Item 4: at the newest resting position no row frame meets the composer's glass.
    static func clearance(_ facts: ShellFacts, appearance: String) -> [GlassVerdict] {
        let composer = facts.frame("composer") ?? .zero
        let overlapping = facts.frames("rows").filter { $0.intersects(composer) }
        return [GlassVerdict(item: 4, state: appearance, outcome: overlapping.isEmpty && composer != .zero ? .passed : .failed, detail: "\(overlapping.count) rows meet the composer")]
    }

    /// Item 5: the facepile and actions capsules, and the two jump pills, show card between them.
    static func grouping(_ capture: GlassCapture, _ facts: ShellFacts, appearance: String) -> [GlassVerdict] {
        guard let cardHex = UInt32(facts.values["cardColour"] ?? "", radix: 16), let a = facts.frame("header.facepile"), let b = facts.frame("header.actions"),
            let c = facts.frame("pills.first"), let d = facts.frame("pills.second")
        else {
            return [GlassVerdict(item: 5, state: appearance, outcome: .failed, detail: "no capsule frames")]
        }
        let card = GlassColour(hex: cardHex)
        let header = capture.colour(at: CGPoint(x: (a.maxX + b.minX) / 2, y: a.midY)).deltaE(to: card)
        let pills = capture.colour(at: CGPoint(x: (c.maxX + d.minX) / 2, y: c.midY)).deltaE(to: card)
        return [GlassVerdict(item: 5, state: appearance, outcome: header <= 2 && pills <= 2 ? .passed : .failed, detail: "gap ΔE header \(header), pills \(pills)")]
    }

    /// Item 7: with the window not key the glass recedes and Send is untinted: its platter carries no green.
    static func inactive(_ capture: GlassCapture, _ facts: ShellFacts, appearance: String) -> [GlassVerdict] {
        guard let send = facts.frame("send") else {
            return [GlassVerdict(item: 7, state: appearance, outcome: .failed, detail: "no Send frame")]
        }
        let platter = capture.colour(at: CGPoint(x: send.minX + 4, y: send.midY))
        let greenness = platter.green - max(platter.red, platter.blue)
        return [GlassVerdict(item: 7, state: "\(appearance) inactive", outcome: greenness < 0.08 ? .passed : .failed, detail: "Send platter green excess \(greenness)")]
    }

    /// Item 8: traffic lights centred 20 pt from the top at x 20, 40 and 60 within 1 pt, clear of the account tile.
    static func trafficLights(_ facts: ShellFacts, state: String) -> [GlassVerdict] {
        let lights = (0..<3).compactMap { facts.frame("trafficLight.\($0)") }
        let account = facts.frame("accountTile") ?? .zero
        let centred = lights.count == 3 && zip(lights, [20.0, 40, 60]).allSatisfy { abs($0.midX - $1) <= 1 && abs($0.midY - 20) <= 1 }
        let clear = lights.allSatisfy { !$0.intersects(account) }
        if facts.values["fullScreen"] == "yes" {
            return [GlassVerdict(item: 8, state: state, outcome: clear ? .passed : .failed, detail: "full screen hides the traffic lights with the toolbar; clear of the account tile: \(clear)")]
        }
        return [GlassVerdict(item: 8, state: state, outcome: centred && clear ? .passed : .failed, detail: "lights \(lights.map { "(\($0.midX), \($0.midY))" }), account tile \(account)")]
    }

    /// Item 9: on Send's tinted platter the glyph reaches 3:1.
    static func tint(_ capture: GlassCapture, _ facts: ShellFacts, appearance: String) -> [GlassVerdict] {
        guard let send = facts.frame("send") else {
            return [GlassVerdict(item: 9, state: appearance, outcome: .failed, detail: "no Send frame")]
        }
        let extremes = capture.extremes(in: send.insetBy(dx: 4, dy: 4))
        let contrast = extremes.light.contrast(with: extremes.dark)
        return [GlassVerdict(item: 9, state: appearance, outcome: contrast >= 3 ? .passed : .failed, detail: "glyph \(contrast):1 on the platter")]
    }

    /// Item 6 and the glass setting's two ends need System Settings switched (Reduce Transparency, Increase Contrast,
    /// the glass setting), which the driver has no command for yet; recorded as not run, never as passed.
    static let notRunHere: [GlassVerdict] = [
        GlassVerdict(
            item: 6, state: "Reduce Transparency and Increase Contrast", outcome: .notRun,
            detail: "FabricTestDriver has no command that switches Reduce Transparency, Increase Contrast or the glass setting; W14.3 and W14.15 run it when one exists")
    ]
}
