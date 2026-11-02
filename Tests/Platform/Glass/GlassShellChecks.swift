import AppKit
import Foundation
import Testing

extension PlatformChecks {
    /// `GlassScreenCheck` on W14.16's probe shell (DESIGN.md 2.9.11, 4.2), with the on-screen probes R2, R4, R15, R16
    /// and R17: the shell shown on the real screen, captured by `FabricTestDriver` with ScreenCaptureKit, the display
    /// settings switched by the driver in System Settings (journaled and restored), and each item and probe written with
    /// its numbers to the run's `glass/verdicts.json` and `glass/probes.json`. 2.9.12's rule reads items 2, 3 and 8 for
    /// `ShellLayout.floatingAllowed`, and the check holds the constant to that rule.
    ///
    /// Every wait is on a signal: the shell's record file appearing (a file-system event), the driver's answer line,
    /// either process's exit. The check reads the driver's status first: with the screen locked, or Screen Recording
    /// or Accessibility not granted, it stops at once with the exact instruction and captures nothing.
    @Suite struct GlassShell {
        /// The nine items in light and dark at both ends of the glass setting, with the window inactive, the sidebar
        /// toggled, in full screen, under Reduce Transparency and under Increase Contrast; then R15's sidebar sizes,
        /// R4's search field widths, R16's toolbar space, R2's corners and R17's platters.
        @Test func glassScreenCheckOnTheProbeShell() async throws {
            // Arrange
            let driver = try TestDriver.connect()
            let status = try await driver.statusBySignal()
            try #require(status.screen == .unlocked, "screen locked: \(status.screen)")
            try #require(status.screenRecording == .granted, "\(status.screenRecordingInstruction)")
            try #require(status.accessibility == .granted, "\(status.instruction)")
            let bundle = try ScratchBundle.assemble(backend: .platformCalls)
            let folder = try Repository.runFolder(named: "glass")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let opened = await Result { () async throws(PlatformCheckError) in try await GlassProbeShell.open(bundle) }
            guard case .success(let shell) = opened else {
                bundle.discard()
                _ = try opened.get()
                return
            }
            var run = GlassRun(driver: driver, shell: shell, folder: folder)

            // Act
            let failure: PlatformCheckError?
            do {
                try await run.measure()
                failure = nil
            } catch {
                failure = error
            }
            let restored = try await driver.answer(to: .restoreAll, timeout: .seconds(180))
            await shell.quit()
            bundle.discard()
            try GlassVerdict.write(run.verdicts, to: folder.appending(path: "verdicts.json"))
            try ProbeAnswer.write(run.answers, to: folder.appending(path: "probes.json"))

            // Assert
            #expect(failure == nil, "\(String(describing: failure))")
            guard case .restored(let report) = restored else {
                Issue.record("restoreAll answered \(restored)")
                return
            }
            #expect(report.remaining.isEmpty, "settings left changed: \(report.remaining)")
            let failed = run.verdicts.filter { $0.outcome == .failed }
            #expect(Set(run.verdicts.map(\.item)) == Set(1...9))
            #expect(!run.verdicts.contains { $0.outcome == .notRun }, "\(run.verdicts.filter { $0.outcome == .notRun }.map(\.summary))")
            // 4.2: items 4 to 7 are fixed where they fail; items 2, 3 and 8 decide the layout; an item 1 failure goes to
            // the band's glows and then the owner, an item 9 failure to `primaryGreen`'s bezel, both recorded in 4.2.
            let mustHold = failed.filter { (4...7).contains($0.item) }
            #expect(mustHold.isEmpty, "\(mustHold.map(\.summary))")
            let layoutItemsHeld = !failed.contains { [2, 3, 8].contains($0.item) }
            #expect(run.floatingAllowed == layoutItemsHeld, "ShellLayout.floatingAllowed is \(run.floatingAllowed); 2.9.12's rule gives \(layoutItemsHeld)")
            #expect(Set(run.answers.map(\.probe)) == ["R2", "R4", "R15", "R16", "R17"])
        }
    }
}

/// One measuring run on the shell: what it changes, captures and concludes.
struct GlassRun {
    /// The driver.
    let driver: TestDriver
    /// The shell.
    let shell: GlassProbeShell
    /// Where captures and results go.
    let folder: URL
    /// The items' verdicts so far.
    private(set) var verdicts: [GlassVerdict] = []
    /// The probes' answers so far.
    private(set) var answers: [ProbeAnswer] = []
    /// `ShellLayout.floatingAllowed` as the shell reports it.
    private(set) var floatingAllowed = true

    /// A run of `shell` through `driver`, writing into `folder`.
    init(driver: TestDriver, shell: GlassProbeShell, folder: URL) {
        self.driver = driver
        self.shell = shell
        self.folder = folder
    }

    /// Everything, in order; settings are restored by the caller.
    mutating func measure() async throws(PlatformCheckError) {
        var rest: [String: GlassCapture] = [:]
        for appearance in ["light", "dark"] {
            _ = try await shell.perform("appearance", argument: appearance)
            for end in GlassEnd.allCases {
                _ = try await driver.change(.glassTint(end.tint))
                let facts = try await shell.perform("settle", argument: "glassTint=\(end.amount)")
                floatingAllowed = facts.values["floatingAllowed"] == "yes"
                let capture = try await GlassCapture.take(facts, by: driver, into: folder, named: "shell-\(appearance)-\(end.rawValue)")
                let state = "\(appearance), \(end.rawValue) glass"
                verdicts += GlassItems.toolbar(capture, facts, state: state)
                verdicts += GlassItems.tint(capture, facts, state: state)
                if end == .clear {
                    rest[appearance] = capture
                    verdicts += GlassItems.seams(capture, facts, state: "\(appearance) at rest")
                    verdicts += GlassItems.corners(capture, facts, state: "\(appearance) at rest")
                    verdicts += GlassItems.clearance(capture, facts, state: "\(appearance) at rest")
                    verdicts += GlassItems.grouping(capture, facts, state: "\(appearance) at rest")
                    verdicts += GlassItems.trafficLights(facts, state: "\(appearance) at rest")
                }
            }
            _ = try await driver.change(.glassTint(.clear))
            _ = try await shell.perform("settle", argument: "glassTint=0")
            let inactive = try await shell.perform("notKey", argument: nil)
            let inactiveCapture = try await GlassCapture.take(inactive, by: driver, into: folder, named: "shell-\(appearance)-inactive")
            verdicts += GlassItems.inactive(inactiveCapture, inactive, state: "\(appearance) inactive")
            _ = try await shell.perform("key", argument: nil)
        }
        try await measureLayoutStates()
        try await measureAccessibilityForms(rest: rest["dark"])
        try await measureProbes(rest: rest)
    }

    /// Items 2, 3 and 8 with the sidebar toggled and in full screen (R1, R3, R5, R6), in dark.
    private mutating func measureLayoutStates() async throws(PlatformCheckError) {
        let toggled = try await shell.perform("sidebar", argument: "hidden")
        verdicts += GlassItems.seams(try await GlassCapture.take(toggled, by: driver, into: folder, named: "shell-sidebar"), toggled, state: "sidebar toggled")
        verdicts += GlassItems.trafficLights(toggled, state: "sidebar toggled")
        _ = try await shell.perform("sidebar", argument: "shown")
        let full = try await shell.perform("fullScreen", argument: "on")
        let fullCapture = try await GlassCapture.take(full, by: driver, into: folder, named: "shell-full-screen")
        verdicts += GlassItems.seams(fullCapture, full, state: "full screen")
        verdicts += GlassItems.corners(fullCapture, full, state: "full screen")
        verdicts += GlassItems.trafficLights(full, state: "full screen")
        _ = try await shell.perform("fullScreen", argument: "off")
    }

    /// Item 6: Reduce Transparency and Increase Contrast switched on in turn, in dark, each against the dark capture
    /// at rest.
    private mutating func measureAccessibilityForms(rest: GlassCapture?) async throws(PlatformCheckError) {
        guard let rest else {
            verdicts.append(GlassVerdict(item: 6, state: "dark", outcome: .failed, detail: "no dark capture at rest to compare with"))
            return
        }
        _ = try await driver.change(.reduceTransparency(.on))
        let reduced = try await shell.perform("settle", argument: "reduceTransparency=on")
        let reducedCapture = try await GlassCapture.take(reduced, by: driver, into: folder, named: "shell-reduce-transparency")
        verdicts += GlassItems.opaqueForm(reducedCapture, reduced, rest: rest, state: "dark, Reduce Transparency")
        _ = try await driver.change(.reduceTransparency(.off))
        _ = try await driver.change(.increaseContrast(.on))
        let increased = try await shell.perform("settle", argument: "reduceTransparency=off,increaseContrast=on")
        let increasedCapture = try await GlassCapture.take(increased, by: driver, into: folder, named: "shell-increase-contrast")
        verdicts += GlassItems.bordered(increasedCapture, increased, state: "dark, Increase Contrast")
        _ = try await driver.change(.increaseContrast(.off))
        _ = try await shell.perform("settle", argument: "increaseContrast=off")
    }

    /// R15, R4, R16, R2 and R17.
    private mutating func measureProbes(rest: [String: GlassCapture]) async throws(PlatformCheckError) {
        var sizes: [String] = []
        for size in [SidebarIconSize.small, .medium, .large] {
            _ = try await driver.change(.sidebarIconSize(size))
            let facts = try await shell.perform("settle", argument: "sidebarSize=\(size.rawValue.lowercased())")
            sizes.append("\(size.rawValue): \(facts.values["rowSize"] ?? "")")
        }
        answers.append(ProbeAnswer.rowSizes(sizes))
        var widths: [String] = []
        for width in [760, 1100, 1440, 1680] {
            let facts = try await shell.perform("resize", argument: String(width))
            widths.append("\(width): \(facts.frame("searchField").map { String(Double($0.width)) } ?? "none") (asked \(facts.values["searchPreferred"] ?? "none"))")
        }
        _ = try await shell.perform("resize", argument: "1440")
        answers.append(ProbeAnswer.searchWidths(widths))
        let plain = try await shell.perform("appearance", argument: "dark")
        let plainCapture = try await GlassCapture.take(plain, by: driver, into: folder, named: "shell-toolbar-plain")
        let spaced = try await shell.perform("space", argument: "on")
        let spacedCapture = try await GlassCapture.take(spaced, by: driver, into: folder, named: "shell-toolbar-space")
        _ = try await shell.perform("space", argument: "off")
        answers.append(ProbeAnswer.toolbarSpace(plain: GlassItems.bandPlatters(plainCapture, plain), spaced: GlassItems.bandPlatters(spacedCapture, spaced)))
        answers.append(ProbeAnswer.corners(GlassItems.cornerRadii(plainCapture, plain), configured: plain.values["cornerRadii"] ?? ""))
        answers.append(ProbeAnswer.platters(GlassItems.platterOffsets(plainCapture, plain)))
    }
}

/// The two ends of the Liquid Glass setting.
enum GlassEnd: String, CaseIterable {
    /// The slider's minimum.
    case clear
    /// The slider's maximum.
    case tinted

    /// The driver's value.
    var tint: GlassTint {
        switch self {
        case .clear: .clear
        case .tinted: .tinted
        }
    }

    /// The amount the shell reads from the global default.
    var amount: Int {
        self == .clear ? 0 : 1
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
        /// This run did not measure the item; `detail` says why.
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
    static func write(_ verdicts: [GlassVerdict], to url: URL) throws(PlatformCheckError) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(verdicts).write(to: url)
        } catch {
            throw .fileFailed("cannot write \(url.path(percentEncoded: false)): \(error)")
        }
    }
}

/// One on-screen probe's answer with its numbers (DESIGN.md 4.2).
struct ProbeAnswer: Codable, Equatable {
    /// "R15".
    let probe: String
    /// What the run found, as 4.2's "Passes when" column asks.
    let passes: Bool
    /// The numbers.
    let detail: String

    /// R15: whether the table's default row size follows System Settings' sidebar icon size.
    static func rowSizes(_ readings: [String]) -> ProbeAnswer {
        ProbeAnswer(probe: "R15", passes: readings == ["Small: small", "Medium: medium", "Large: large"], detail: readings.joined(separator: "; "))
    }

    /// R4: the search field's width at 760, 1100, 1440 and 1680 pt against 3.3.2's 289, 418, 547 and 640 pt.
    static func searchWidths(_ readings: [String]) -> ProbeAnswer {
        let expected = ["760": 289.0, "1100": 418, "1440": 547, "1680": 640]
        let within = readings.allSatisfy { reading in
            let parts = reading.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            let measured = parts.count == 2 ? parts[1].split(separator: " ").first.map(String.init) : nil
            guard parts.count == 2, let target = expected[parts[0]], let width = measured.flatMap(Double.init) else {
                return false
            }
            return abs(width - target) <= 1
        }
        return ProbeAnswer(probe: "R4", passes: within, detail: readings.joined(separator: "; "))
    }

    /// R16: whether a fixed space between Show Sidebar and Back and Forward splits their glass into separate platters.
    static func toolbarSpace(plain: [ClosedRange<Int>], spaced: [ClosedRange<Int>]) -> ProbeAnswer {
        ProbeAnswer(
            probe: "R16", passes: spaced.count > plain.count,
            detail: "platters along the band without the space \(plain.map { "\($0.lowerBound)-\($0.upperBound)" }), with it \(spaced.map { "\($0.lowerBound)-\($0.upperBound)" })")
    }

    /// R2: whether the glass's measured corners follow its `cornerConfiguration` within 1 pt.
    static func corners(_ measured: [Double], configured: String) -> ProbeAnswer {
        let wanted = configured.split(separator: ",").compactMap { Double($0) }
        let follows = measured.count == 4 && wanted.count == 4 && zip(measured, wanted).allSatisfy { abs($0 - $1) <= 1 }
        return ProbeAnswer(probe: "R2", passes: follows, detail: "configured \(wanted), measured \(measured.map { ($0 * 10).rounded() / 10 })")
    }

    /// R17: whether the screen's platters sit at the frames the offscreen render's emulation draws them at, within 1 pt.
    static func platters(_ offsets: [String: Double]) -> ProbeAnswer {
        ProbeAnswer(
            probe: "R17", passes: !offsets.isEmpty && offsets.values.allSatisfy { $0 <= 1 },
            detail: offsets.sorted { $0.key < $1.key }.map { "\($0.key) \(($0.value * 10).rounded() / 10) pt" }.joined(separator: ", "))
    }

    /// Writes the answers as JSON.
    static func write(_ answers: [ProbeAnswer], to url: URL) throws(PlatformCheckError) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(answers).write(to: url)
        } catch {
            throw .fileFailed("cannot write \(url.path(percentEncoded: false)): \(error)")
        }
    }
}

/// The probe shell running in the scratch bundle, reached over its glass channel; every answer is waited for on the
/// record file it writes or on its exit.
struct GlassProbeShell {
    /// The bundle.
    let bundle: ScratchBundle
    /// The shell's process.
    let pid: Int32

    /// Starts the shell (`--platform-probe=glass-shell`) as a new instance through LaunchServices and waits for its
    /// window to be visible: the probe records `glassShellShown` when the window's occlusion state holds `.visible`
    /// and a frame has ticked.
    static func open(_ bundle: ScratchBundle) async throws(PlatformCheckError) -> GlassProbeShell {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--platform-probe=glass-shell"]
        configuration.activates = true
        let application: NSRunningApplication
        do {
            application = try await NSWorkspace.shared.openApplication(at: bundle.app, configuration: configuration)
        } catch {
            throw .processFailed("LaunchServices could not open the glass shell: \(error)")
        }
        let shell = GlassProbeShell(bundle: bundle, pid: application.processIdentifier)
        do {
            _ = try await shell.record("the glass shell's window") { $0.kind == .glassShellShown }
        } catch {
            application.terminate()
            throw error
        }
        return shell
    }

    /// The first record matching `predicate`, waited for on the results folder's changes; thrown when the shell exits
    /// first.
    func record(_ what: String, matching predicate: @escaping (ProbeRecord) -> Bool) async throws(PlatformCheckError) -> ProbeRecord {
        let bundle = self.bundle
        let found = try await SignalWait.until(bundle.results, orExitOf: pid) { () throws(PlatformCheckError) in
            try bundle.records().first { predicate($0) || $0.kind == .glassShellLocked }
        }
        guard let found else {
            throw .processFailed("the glass shell (pid \(pid)) exited before \(what)")
        }
        guard found.kind != .glassShellLocked else {
            throw .driverFailed("screen locked while waiting for \(what): the glass check stops; unlock the Mac and run it again")
        }
        return found
    }

    /// Performs `command` and returns the facts the shell records once it has settled.
    func perform(_ command: String, argument: String?) async throws(PlatformCheckError) -> ShellFacts {
        let token = UUID().uuidString
        var info = ["command": command, "token": token]
        info["argument"] = argument
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(ScratchBundle.identifier).probe.glass"), object: nil, userInfo: info, deliverImmediately: true)
        let record = try await record("the glass shell's \(command) \(argument ?? "")") { $0.kind == .glassShellChanged && $0.token == token }
        guard record.values["settled"] == "yes" else {
            throw .driverFailed("the glass shell never reached \(command) \(argument ?? "") within its frame budget: \(record.values)")
        }
        return ShellFacts(values: record.values)
    }

    /// Asks the shell to quit and waits for its exit.
    func quit() async {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(ScratchBundle.identifier).probe.glass"), object: nil, userInfo: ["command": "quit", "token": "quit"],
            deliverImmediately: true)
        _ = try? await SignalWait.until(bundle.results, orExitOf: pid) { () throws(PlatformCheckError) -> Bool? in nil }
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

    /// A recorded colour, `rrggbb`.
    func colour(_ key: String) -> GlassColour? {
        UInt32(values[key] ?? "", radix: 16).map(GlassColour.init(hex:))
    }

    /// The field's expected colours along the band at y 20, one per point from x 60.
    var bandRow: [GlassColour] {
        (values["bandRow"] ?? "").split(separator: ";").compactMap { UInt32($0, radix: 16).map(GlassColour.init(hex:)) }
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
    static func take(_ facts: ShellFacts, by driver: TestDriver, into folder: URL, named name: String) async throws(PlatformCheckError) -> GlassCapture {
        let path = folder.appending(path: name + ".png").path(percentEncoded: false)
        let result = try await driver.answer(to: .capture(windowNumber: facts.windowNumber, path: path))
        guard case .captured(let report) = result, let data = try? Data(contentsOf: URL(filePath: report.path)), let image = NSBitmapImageRep(data: data) else {
            throw .driverFailed("capture of window \(facts.windowNumber): \(result)")
        }
        guard image.colorSpace.localizedName?.contains("sRGB") == true else {
            throw .driverFailed("capture of window \(facts.windowNumber) is in \(image.colorSpace), not sRGB")
        }
        return GlassCapture(image: image, scale: report.scale)
    }

    /// The colour at a window point (top leading origin).
    func colour(at point: CGPoint) -> GlassColour {
        pixel(x: Int(point.x * scale), y: Int(point.y * scale))
    }

    /// The colour of one pixel, as stored: the driver asks ScreenCaptureKit for sRGB, and the pixels are read without
    /// converting them again (AppKit's conversion of a pixel's colour to `NSColorSpace.sRGB` moved #1F4FD8 to #2868E0).
    func pixel(x: Int, y: Int) -> GlassColour {
        guard let colour = image.colorAt(x: x, y: y) else {
            return GlassColour(red: 0, green: 0, blue: 0)
        }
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

    /// The colours at a grid of points inside `rect`, `inset` from its edges.
    func samples(in rect: CGRect, inset: Double) -> [GlassColour] {
        let inner = rect.insetBy(dx: inset, dy: inset)
        guard inner.width > 0, inner.height > 0 else {
            return []
        }
        return stride(from: inner.minY, through: inner.maxY, by: max(1, inner.height / 4)).flatMap { y in
            stride(from: inner.minX, through: inner.maxX, by: max(1, inner.width / 8)).map { x in colour(at: CGPoint(x: x, y: y)) }
        }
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
        return ((a.l - b.l) * (a.l - b.l) + (a.a - b.a) * (a.a - b.a) + (a.b - b.b) * (a.b - b.b)).squareRoot()
    }

    /// CIELAB, D65.
    private var lab: Lab {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let r = linear(red), g = linear(green), b = linear(blue)
        let x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047, y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
        func f(_ v: Double) -> Double { v > 0.008856 ? pow(v, 1.0 / 3.0) : 7.787 * v + 16.0 / 116.0 }
        return Lab(l: 116 * f(y) - 16, a: 500 * (f(x) - f(y)), b: 200 * (f(y) - f(z)))
    }
}

/// A CIELAB colour.
struct Lab {
    /// Lightness.
    let l: Double
    /// Green to red.
    let a: Double
    /// Blue to yellow.
    let b: Double
}
