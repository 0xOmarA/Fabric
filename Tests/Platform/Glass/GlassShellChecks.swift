import AppKit
import FabricCore
import Foundation
import Testing

extension PlatformChecks {
    /// `GlassScreenCheck` on W14.16's probe shell (DESIGN.md 2.9.11, 4.2), with the on-screen probes R2, R15 and R17,
    /// the production toolbar's band checks B1 to B4 (3.3.2), and the broken runs of the probes measured on screen: the shell shown on the real screen, captured by
    /// `FabricTestDriver` with ScreenCaptureKit, the display settings switched by the driver in System Settings
    /// (journaled and restored), and each item and probe written with its numbers to the run's
    /// `glass/<check>/verdicts.json` and `glass/<check>/probes.json`. 2.9.12's rule reads items 2, 3 and 8 for
    /// `ShellLayout.floatingAllowed`, and each check holds the constant to that rule for the items it measures.
    ///
    /// The run is split so each check stays inside the `platform` class's ceiling (scripts/test-classes.txt): one per
    /// appearance with both glass ends and the inactive window, one for the layout states, one for Reduce
    /// Transparency and Increase Contrast, one per group of probes, and two for the broken runs. Each starts its own
    /// shell and restores every setting it changed.
    ///
    /// Every wait is on a signal: the shell's record file appearing (a file-system event), the driver's answer line,
    /// either process's exit. Each check reads the driver's status first: with the screen locked, or Accessibility not
    /// granted, it stops at once with the exact instruction and captures nothing.
    ///
    /// The capture is the one screen capture of the tests, an exception the product owner approved on 2026-11-09
    /// (docs/TESTING.md section 2 "Devices"): it runs only here, in `scripts/test.sh platform --opt-in`, never in a
    /// default or affected run (`AffectedSelectionTests.noDefaultOrAffectedRunSelectsTheGlassScreenCheck`); it
    /// captures only the shell's own window (`WindowCapture.capturableOwner`); and it never asks for the Screen
    /// Recording grant. Without the grant every check is skipped as not granted, so nothing raises the prompt. The
    /// shell's windows follow `FABRIC_WINDOW_SCREEN=builtin` onto the Mac's built-in display (`expectPlacement`). Every
    /// check measures the shell as the frontmost app, with its window key, and so takes the person's focus: each is
    /// skipped whenever the run asks for the built-in display (`.takesFocus`), and runs when the owner starts the suite
    /// at the Mac outside the queue.
    @Suite(.enabled(if: GlassGrant.screenRecordingIsNotRefused(), "Screen Recording not granted to Fabric Test Driver: the glass checks skip and never ask; the owner's one-time step is in Tests/Platform/ManualChecks.md"))
    struct GlassShell {
        /// The nine items' light half: at both ends of the glass setting items 1 and 9; at the clear end items 2, 3,
        /// 4, 5 and 8; with the window inactive item 7.
        @Test(.opensSystemSettingsOrControlCenter, .takesFocus) func glassItemsInLightAtBothGlassEnds() async throws {
            // Arrange
            var run = try await GlassRun.open("light")

            // Act
            let failure = await run.attempt { run throws(PlatformCheckError) in try await run.measureAppearance(dark: false) }
            let restored = try await run.finish()

            // Assert
            run.expect(failure: failure, restored: restored, items: [1, 2, 3, 4, 5, 7, 8, 9], probes: [])
        }

        /// The nine items' dark half, as `glassItemsInLightAtBothGlassEnds` measures them in light.
        @Test(.opensSystemSettingsOrControlCenter, .takesFocus) func glassItemsInDarkAtBothGlassEnds() async throws {
            // Arrange
            var run = try await GlassRun.open("dark")

            // Act
            let failure = await run.attempt { run throws(PlatformCheckError) in try await run.measureAppearance(dark: true) }
            let restored = try await run.finish()

            // Assert
            run.expect(failure: failure, restored: restored, items: [1, 2, 3, 4, 5, 7, 8, 9], probes: [])
        }

        /// Items 2 and 8 with the sidebar toggled, and items 2, 3 and 8 in full screen, in dark (R1, R3, R5, R6).
        @Test(.opensSystemSettingsOrControlCenter, .takesFocus) func glassLayoutItemsWithTheSidebarToggledAndInFullScreen() async throws {
            // Arrange
            var run = try await GlassRun.open("layout")

            // Act
            let failure = await run.attempt { run throws(PlatformCheckError) in try await run.measureLayoutStates() }
            let restored = try await run.finish()

            // Assert
            run.expect(failure: failure, restored: restored, items: [2, 3, 8], probes: [])
        }

        /// Item 6 in dark: the system's opaque glass under Reduce Transparency and the bordered glass under Increase
        /// Contrast, each against the dark capture at rest.
        @Test(.opensSystemSettingsOrControlCenter, .takesFocus) func glassOpaqueAndBorderedFormsUnderReduceTransparencyAndIncreaseContrast() async throws {
            // Arrange
            var run = try await GlassRun.open("accessibility")

            // Act
            let failure = await run.attempt { run throws(PlatformCheckError) in try await run.measureAccessibilityForms() }
            let restored = try await run.finish()

            // Assert
            run.expect(failure: failure, restored: restored, items: [6], probes: [])
        }

        /// R15: the source-list table's effective row size read with System Settings' sidebar icon size at small,
        /// medium and large.
        @Test(.opensSystemSettingsOrControlCenter, .takesFocus) func glassProbeRowSizeFollowsTheSidebarIconSize() async throws {
            // Arrange
            var run = try await GlassRun.open("r15")

            // Act
            let failure = await run.attempt { run throws(PlatformCheckError) in try await run.measureRowSizes() }
            let restored = try await run.finish()

            // Assert
            run.expect(failure: failure, restored: restored, items: [], probes: ["R15"])
        }

        /// The production toolbar (`MainToolbar`, 3.3.2) on screen, which offscreen renders cannot show: B1 the band item
        /// fills the compact toolbar and places Show Sidebar, the arrows and the search field where its rules say at
        /// window widths of 760, 1100, 1440 and 1680 pt; B2 the borderless band gets no platter, the field showing
        /// between and around its controls; B3 a drag on its empty part moves the window and B4 a double click there
        /// acts as the title bar's (the person's Double-click a window's title bar setting). The toolbar holds nothing for
        /// a call, as Slack's title bar holds nothing for a huddle.
        @Test(.takesFocus) func toolbarGeometryMatchesSpec() async throws {
            // Arrange
            var run = try await GlassRun.open("toolbar-band")

            // Act
            let failure = await run.attempt { run throws(PlatformCheckError) in try await run.measureBand(broken: false) }
            let restored = try await run.finish()

            // Assert
            run.expect(failure: failure, restored: restored, items: [], probes: ["B1", "B2", "B3", "B4"])
            let failing = run.answers.filter { !$0.passes }
            #expect(failing.isEmpty, "\(failing.map { "\($0.probe) \($0.detail)" })")
        }

        /// R2 and R17 on the dark card: the corner probe's radii and the platters' edges against the emulation's frames.
        @Test(.opensSystemSettingsOrControlCenter, .takesFocus) func glassProbesCornersAndPlatters() async throws {
            // Arrange
            var run = try await GlassRun.open("r2-r17")

            // Act
            let failure = await run.attempt { run throws(PlatformCheckError) in try await run.measureToolbarCornersAndPlatters() }
            let restored = try await run.finish()

            // Assert
            run.expect(failure: failure, restored: restored, items: [], probes: ["R2", "R17"])
        }

        /// The broken runs of the items that answer R1, R3, R5, R6, R7, R10 and R11, in dark at the clear end: with the
        /// wash moved off the pane's edge item 2 fails, with square card corners item 3, with the account tile under
        /// the traffic lights item 8, with the header's capsules merged item 5, with the placeholder in the band's
        /// colour item 1, and with Send's glyph taken away item 9.
        @Test(.opensSystemSettingsOrControlCenter, .takesFocus) func glassItemsFailOnABrokenShell() async throws {
            // Arrange
            var run = try await GlassRun.open("broken-items")

            // Act
            let failure = await run.attempt { run throws(PlatformCheckError) in try await run.measureBrokenItems() }
            let restored = try await run.finish()

            // Assert
            run.expectBroken(failure: failure, restored: restored, items: [1, 2, 3, 5, 8, 9], probes: [])
        }

        /// The broken runs of R2, R15 and R17: corners configured otherwise than reported, a table that pins its row size
        /// and platter frames moved 6 pt; each answer fails.
        @Test(.opensSystemSettingsOrControlCenter, .takesFocus) func glassProbesFailOnABrokenShell() async throws {
            // Arrange
            var run = try await GlassRun.open("broken-probes")

            // Act
            let failure = await run.attempt { run throws(PlatformCheckError) in try await run.measureBrokenProbes() }
            let restored = try await run.finish()

            // Assert
            run.expectBroken(failure: failure, restored: restored, items: [], probes: ["R2", "R15", "R17"])
        }

        /// The broken run of B1 to B4: with the band item held to 500 pt B1 fails, with a fill behind the band (a
        /// platter's stand-in) B2, and with a view over the band's empty part that keeps the mouse to itself B3 and B4.
        @Test(.takesFocus) func toolbarBandChecksFailOnABrokenShell() async throws {
            // Arrange
            var run = try await GlassRun.open("broken-toolbar-band")

            // Act
            let failure = await run.attempt { run throws(PlatformCheckError) in try await run.measureBand(broken: true) }
            let restored = try await run.finish()

            // Assert
            run.expectBroken(failure: failure, restored: restored, items: [], probes: ["B1", "B2", "B3", "B4"])
        }
    }
}

/// Whether the glass checks may capture: the driver's own reading of its Screen Recording grant, which never prompts.
enum GlassGrant {
    /// False only when the run's driver reports the grant missing, so the checks skip as not granted; outside the
    /// opted-in suite, or when the driver cannot be reached, true, and the suite's opt-in trait or `GlassRun.open`
    /// says why the check does not run.
    static func screenRecordingIsNotRefused() -> Bool {
        guard PlatformSuite.isOptedIn, let status = try? TestDriver.connect().currentStatus() else {
            return true
        }
        return status.screenRecording != .notGranted
    }
}

/// One check's run on its own shell: what it changes, captures and concludes.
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

    /// Reads the driver's status, stops with the exact instruction when the screen is locked or a grant is missing,
    /// then assembles the scratch bundle and shows the shell, writing into `glass/<name>/` of the run's folder.
    static func open(_ name: String) async throws -> GlassRun {
        let driver = try TestDriver.connect()
        let status = try await driver.statusBySignal()
        try #require(status.screen == .unlocked, "\(GlassRun.screenLockedInstruction)")
        try #require(status.screenRecording == .granted, "\(status.screenRecordingInstruction)")
        try #require(status.accessibility == .granted, "\(status.instruction)")
        let bundle = try ScratchBundle.assemble(backend: .platformCalls)
        let folder = try Repository.runFolder(named: "glass").appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let opened = await Result { () async throws(PlatformCheckError) in try await GlassProbeShell.open(bundle) }
        switch opened {
        case .success(let shell):
            return GlassRun(driver: driver, shell: shell, folder: folder)
        case .failure(let error):
            bundle.discard()
            throw error
        }
    }

    /// What the owner does when the screen is locked (the driver's `ScreenLockCheck` says the same).
    static let screenLockedInstruction = "The screen is locked, so no interface step or screen capture can run. Unlock the Mac and keep it awake "
        + "(the runner holds `caffeinate -d -i` for the run), then start the run again."

    /// Runs `body` on this run and returns what it threw, so the settings are restored whatever happened.
    mutating func attempt(_ body: (inout GlassRun) async throws(PlatformCheckError) -> Void) async -> PlatformCheckError? {
        do {
            try await body(&self)
            return nil
        } catch {
            return error
        }
    }

    /// Restores every setting the driver changed, quits the shell, discards its bundle and writes the verdicts and
    /// answers.
    func finish() async throws -> DriverResult {
        let restored = try await driver.answer(to: .restoreAll, timeout: .seconds(180))
        await shell.quit()
        shell.bundle.discard()
        try GlassVerdict.write(verdicts, to: folder.appending(path: "verdicts.json"))
        try ProbeAnswer.write(answers, to: folder.appending(path: "probes.json"))
        return restored
    }

    /// The assertions every measuring check makes: no step failed, every setting is restored, exactly `items` were
    /// measured and none was left unmeasured, items 4 to 7 hold, the probes in `probes` answered, and
    /// `ShellLayout.floatingAllowed` agrees with 2.9.12's rule for the items measured here (false when item 2, 3 or 8
    /// failed).
    func expect(failure: PlatformCheckError?, restored: DriverResult, items: Set<Int>, probes: Set<String>) {
        #expect(failure == nil, "\(String(describing: failure))")
        expectRestored(restored)
        expectPlacement()
        let failed = verdicts.filter { $0.outcome == .failed }
        #expect(Set(verdicts.map(\.item)) == items)
        #expect(!verdicts.contains { $0.outcome == .notRun }, "\(verdicts.filter { $0.outcome == .notRun }.map(\.summary))")
        let mustHold = failed.filter { (4...7).contains($0.item) }
        #expect(mustHold.isEmpty, "\(mustHold.map(\.summary))")
        let layoutFailures = failed.filter { [2, 3, 8].contains($0.item) }
        #expect(!floatingAllowed || layoutFailures.isEmpty, "ShellLayout.floatingAllowed is true, but 2.9.12's rule gives false: \(layoutFailures.map(\.summary))")
        #expect(Set(answers.map(\.probe)) == probes)
    }

    /// The assertions of a broken run: no step failed, every setting is restored, each of `items` was measured and
    /// failed in every state, and each probe of `probes` answered and failed.
    func expectBroken(failure: PlatformCheckError?, restored: DriverResult, items: Set<Int>, probes: Set<String>) {
        #expect(failure == nil, "\(String(describing: failure))")
        expectRestored(restored)
        expectPlacement()
        #expect(Set(verdicts.map(\.item)) == items)
        let held = verdicts.filter { $0.outcome != .failed }
        #expect(held.isEmpty, "a broken item held: \(held.map(\.summary))")
        #expect(Set(answers.map(\.probe)) == probes)
        let passing = answers.filter(\.passes)
        #expect(passing.isEmpty, "a broken probe passed: \(passing.map { "\($0.probe) \($0.detail)" })")
    }

    /// `restoreAll` put every setting back.
    private func expectRestored(_ restored: DriverResult) {
        guard case .restored(let report) = restored else {
            Issue.record("restoreAll answered \(restored)")
            return
        }
        #expect(report.remaining.isEmpty, "settings left changed: \(report.remaining)")
    }

    /// The shell's window showed where the run asked: with `FABRIC_WINDOW_SCREEN=builtin` and the built-in display
    /// connected beside another, on the built-in display, never the owner's external one.
    private func expectPlacement() {
        let shown = shell.shown.values
        #expect(shown["screenAsked"] == GlassProbeShell.windowScreen ?? "", "the shell read \(shown["screenAsked"] ?? "nothing")")
        let builtinAsked = shown["screenAsked"] == "builtin" && shown["builtinBeside"] == "yes"
        #expect(!builtinAsked || shown["windowScreen"] == "builtin", "asked for the built-in display, shown on \(shown["windowScreen"] ?? "no screen")")
    }

    /// The items of one appearance: at both glass ends items 1 and 9, at the clear end 2, 3, 4, 5 and 8, then item 7
    /// with the window inactive.
    mutating func measureAppearance(dark: Bool) async throws(PlatformCheckError) {
        let appearance = dark ? "dark" : "light"
        _ = try await shell.perform("appearance", argument: appearance)
        for end in GlassEnd.allCases {
            let facts = try await settle(end)
            let shot = try await capture(facts, named: "shell-\(appearance)-\(end.rawValue)")
            let state = "\(appearance), \(end.rawValue) glass"
            verdicts += GlassItems.toolbar(shot, facts, state: state)
            verdicts += GlassItems.tint(shot, facts, state: state)
            if end == .clear {
                verdicts += GlassItems.seams(shot, facts, state: "\(appearance) at rest")
                verdicts += GlassItems.corners(shot, facts, state: "\(appearance) at rest")
                verdicts += GlassItems.clearance(shot, facts, state: "\(appearance) at rest")
                verdicts += GlassItems.grouping(shot, facts, state: "\(appearance) at rest")
                verdicts += GlassItems.trafficLights(facts, state: "\(appearance) at rest")
            }
        }
        _ = try await settle(.clear)
        let inactive = try await shell.perform("notKey", argument: nil)
        let inactiveCapture = try await capture(inactive, named: "shell-\(appearance)-inactive")
        verdicts += GlassItems.inactive(inactiveCapture, inactive, state: "\(appearance) inactive")
        _ = try await shell.perform("key", argument: nil)
    }

    /// Items 2 and 8 with the sidebar toggled, and 2, 3 and 8 in full screen, in dark at the clear end.
    mutating func measureLayoutStates() async throws(PlatformCheckError) {
        _ = try await shell.perform("appearance", argument: "dark")
        _ = try await settle(.clear)
        let toggled = try await shell.perform("sidebar", argument: "hidden")
        verdicts += GlassItems.seams(try await capture(toggled, named: "shell-sidebar"), toggled, state: "sidebar toggled")
        verdicts += GlassItems.trafficLights(toggled, state: "sidebar toggled")
        _ = try await shell.perform("sidebar", argument: "shown")
        let full = try await shell.perform("fullScreen", argument: "on")
        let fullCapture = try await capture(full, named: "shell-full-screen")
        verdicts += GlassItems.seams(fullCapture, full, state: "full screen")
        verdicts += GlassItems.corners(fullCapture, full, state: "full screen")
        verdicts += GlassItems.trafficLights(full, state: "full screen")
        _ = try await shell.perform("fullScreen", argument: "off")
    }

    /// Item 6: the dark capture at rest, then Reduce Transparency and Increase Contrast switched on in turn.
    mutating func measureAccessibilityForms() async throws(PlatformCheckError) {
        _ = try await shell.perform("appearance", argument: "dark")
        let rest = try await capture(try await settle(.clear), named: "shell-dark-rest")
        _ = try await driver.change(.reduceTransparency(.on))
        let reduced = try await shell.perform("settle", argument: "reduceTransparency=on")
        let reducedCapture = try await capture(reduced, named: "shell-reduce-transparency")
        verdicts += GlassItems.opaqueForm(reducedCapture, reduced, rest: rest, state: "dark, Reduce Transparency")
        _ = try await driver.change(.reduceTransparency(.off))
        _ = try await driver.change(.increaseContrast(.on))
        let increased = try await shell.perform("settle", argument: "reduceTransparency=off,increaseContrast=on")
        let increasedCapture = try await capture(increased, named: "shell-increase-contrast")
        verdicts += GlassItems.bordered(increasedCapture, increased, state: "dark, Increase Contrast")
    }

    /// R15: the row size at each of the three sidebar icon sizes.
    mutating func measureRowSizes() async throws(PlatformCheckError) {
        var sizes: [String] = []
        for size in SidebarIconSize.allCases {
            sizes.append(try await rowSize(at: size))
        }
        answers.append(ProbeAnswer.rowSizes(sizes))
    }

    /// B1 to B4 on the production toolbar in light (DESIGN.md 3.3.2); a broken run first breaks the band three ways.
    mutating func measureBand(broken: Bool) async throws(PlatformCheckError) {
        _ = try await shell.perform("appearance", argument: "light")
        if broken {
            for breakage in ["bandNarrow", "bandPlatter", "bandBlocker"] {
                _ = try await shell.perform("break", argument: breakage)
            }
        }
        var readings: [String] = []
        var placed = true
        for width in [760, 1100, 1440, 1680] {
            let facts = try await shell.perform("resize", argument: String(width))
            let (holds, reading) = BandMeasure.placement(facts, windowWidth: Double(width))
            placed = placed && holds
            readings.append(reading)
        }
        answers.append(ProbeAnswer(probe: "B1", passes: placed, detail: readings.joined(separator: "; ")))
        let rest = try await shell.perform("resize", argument: "1440")
        let shot = try await GlassCapture.take(rest, by: driver, into: folder, named: "toolbar-band")
        answers.append(BandMeasure.platter(shot, rest))
        answers.append(try await gesture(.drag, on: rest))
        answers.append(try await gesture(.doubleClick, on: rest))
    }

    /// B3 (`drag`) or B4 (`doubleClick`): the gesture on the band's empty part, halfway from the search field's end to
    /// the band's, posted by the driver as a hand would; the window's frame after it, against what the title bar does;
    /// then the window put back.
    private func gesture(_ kind: PointerKind, on facts: ShellFacts) async throws(PlatformCheckError) -> ProbeAnswer {
        guard let band = facts.frame("band"), let field = facts.frame("searchField"), let before = facts.values["screenFrame"],
            let screen = BandMeasure.frame(before)
        else {
            throw .driverFailed("the shell reported no band, search field or screen frame: \(facts.values.keys.sorted())")
        }
        let point = CGPoint(x: screen.minX + (field.maxX + band.maxX) / 2, y: screen.minY + band.midY)
        let move = kind == .drag ? CGSize(width: 60, height: 40) : .zero
        let result = try await driver.answer(
            to: .pointer(gesture: PointerGesture(kind: kind, x: point.x, y: point.y, dx: move.width, dy: move.height)))
        guard result == .pointed else {
            throw .driverFailed("the driver did not post the \(kind.rawValue): \(result)")
        }
        let after = try await shell.observe("awaitFrame", argument: before)
        _ = try await shell.perform("restoreFrame", argument: before)
        return kind == .drag
            ? BandMeasure.drag(before: screen, after: after, by: move, at: point)
            : BandMeasure.doubleClick(before: screen, after: after, action: facts.values["doubleClickAction"] ?? "Maximize", at: point)
    }

    /// R2 and R17 in dark at the clear end.
    mutating func measureToolbarCornersAndPlatters() async throws(PlatformCheckError) {
        _ = try await shell.perform("appearance", argument: "dark")
        let plain = try await settle(.clear)
        let plainCapture = try await capture(plain, named: "shell-toolbar-plain")
        answers.append(ProbeAnswer.corners(GlassItems.cornerRadii(plainCapture, plain), configured: plain.values["cornerRadii"] ?? ""))
        answers.append(ProbeAnswer.platters(GlassItems.platterOffsets(plainCapture, plain)))
    }

    /// The broken runs of items 2, 3, 8, 5, 1 and 9 in dark at the clear end, one breakage after another; each
    /// breakage leaves the earlier items' subjects alone, so each item reads only its own.
    mutating func measureBrokenItems() async throws(PlatformCheckError) {
        _ = try await shell.perform("appearance", argument: "dark")
        _ = try await settle(.clear)
        let steps: [(breakage: String, measure: (GlassCapture, ShellFacts, String) -> [GlassVerdict])] = [
            ("seam", GlassItems.seams), ("cardCorner", GlassItems.corners), ("lights", { _, facts, state in GlassItems.trafficLights(facts, state: state) }),
            ("grouping", GlassItems.grouping), ("placeholder", GlassItems.toolbar), ("sendTint", GlassItems.tint),
        ]
        for step in steps {
            let facts = try await shell.perform("break", argument: step.breakage)
            let broken = try await capture(facts, named: "broken-\(step.breakage)")
            verdicts += step.measure(broken, facts, "dark, broken \(step.breakage)")
        }
    }

    /// The broken runs of R15, R2 and R17.
    mutating func measureBrokenProbes() async throws(PlatformCheckError) {
        _ = try await shell.perform("break", argument: "rowSize")
        answers.append(ProbeAnswer.rowSizes([try await rowSize(at: .small)]))
        _ = try await shell.perform("appearance", argument: "dark")
        _ = try await settle(.clear)
        for breakage in ["corners", "platters"] {
            _ = try await shell.perform("break", argument: breakage)
        }
        let plain = try await shell.perform("settle", argument: "glassTint=0")
        let plainCapture = try await capture(plain, named: "broken-toolbar-plain")
        answers.append(ProbeAnswer.corners(GlassItems.cornerRadii(plainCapture, plain), configured: plain.values["cornerRadii"] ?? ""))
        answers.append(ProbeAnswer.platters(GlassItems.platterOffsets(plainCapture, plain)))
    }

    /// The glass setting at `end`, settled; the facts update `floatingAllowed`.
    private mutating func settle(_ end: GlassEnd) async throws(PlatformCheckError) -> ShellFacts {
        _ = try await driver.change(.glassTint(end.tint))
        let facts = try await shell.perform("settle", argument: "glassTint=\(end.amount)")
        floatingAllowed = facts.values["floatingAllowed"] == "yes"
        return facts
    }

    /// The window as `facts` describe it, captured into `<name>.png`.
    private func capture(_ facts: ShellFacts, named name: String) async throws(PlatformCheckError) -> GlassCapture {
        try await GlassCapture.take(facts, by: driver, into: folder, named: name)
    }

    /// The table's row size with the sidebar icon size at `size`, as "Small: small".
    private func rowSize(at size: SidebarIconSize) async throws(PlatformCheckError) -> String {
        _ = try await driver.change(.sidebarIconSize(size))
        let facts = try await shell.perform("settle", argument: "sidebarSize=\(size.rawValue.lowercased())")
        return "\(size.rawValue): \(facts.values["rowSize"] ?? "")"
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
    /// The facts the shell recorded once its window was visible, where it showed among them.
    let shown: ShellFacts

    /// The run's `FABRIC_WINDOW_SCREEN` (the machine queue sets `builtin`), passed on to the shell, which LaunchServices
    /// starts outside this process's environment.
    static var windowScreen: String? {
        ProcessInfo.processInfo.environment["FABRIC_WINDOW_SCREEN"]
    }

    /// Starts the shell (`--platform-probe=glass-shell`) as a new instance through LaunchServices, activated as the
    /// checks measure it, and waits for its window to be visible: the probe records `glassShellShown` when the window's
    /// occlusion state holds `.visible` and a frame has ticked. Every check that starts it carries `.takesFocus`; should
    /// one start it while the run asks for the built-in display, neither the launch nor the shell activates
    /// (`WindowScreenRequest.allowsActivation`, `ProbeFocus`).
    static func open(_ bundle: ScratchBundle) async throws(PlatformCheckError) -> GlassProbeShell {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--platform-probe=glass-shell"]
        configuration.activates = WindowScreenRequest.allowsActivation(ProcessInfo.processInfo.environment)
        if let screen = windowScreen {
            configuration.environment = ["FABRIC_WINDOW_SCREEN": screen]
        }
        let application: NSRunningApplication
        do {
            application = try await NSWorkspace.shared.openApplication(at: bundle.app, configuration: configuration)
        } catch {
            throw .processFailed("LaunchServices could not open the glass shell: \(error)")
        }
        let starting = GlassProbeShell(bundle: bundle, pid: application.processIdentifier, shown: ShellFacts(values: [:]))
        do {
            let record = try await starting.record("the glass shell's window") { $0.kind == .glassShellShown }
            return GlassProbeShell(bundle: bundle, pid: starting.pid, shown: ShellFacts(values: record.values))
        } catch {
            application.terminate()
            throw error
        }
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

    /// Performs `command` and returns the facts the shell records, settled or not (`settled` says which): for a wait
    /// whose condition may rightly never hold, as `awaitFrame` after a gesture the title bar ignores.
    func observe(_ command: String, argument: String?) async throws(PlatformCheckError) -> ShellFacts {
        let token = UUID().uuidString
        var info = ["command": command, "token": token]
        info["argument"] = argument
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("\(ScratchBundle.identifier).probe.glass"), object: nil, userInfo: info, deliverImmediately: true)
        let record = try await record("the glass shell's \(command) \(argument ?? "")") { $0.kind == .glassShellChanged && $0.token == token }
        return ShellFacts(values: record.values)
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

    /// The field's expected colours near the band's top, at y 9, one per point from x 60.
    var bandRowTop: [GlassColour] {
        (values["bandRowTop"] ?? "").split(separator: ";").compactMap { UInt32($0, radix: 16).map(GlassColour.init(hex:)) }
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

/// The band checks' measures (DESIGN.md 3.3.2), read from the shell's facts and a capture.
enum BandMeasure {
    /// A frame written "x,y,w,h".
    static func frame(_ text: String) -> CGRect? {
        let parts = text.split(separator: ",").compactMap { Double($0) }
        return parts.count == 4 ? CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3]) : nil
    }

    /// B1 at one window width: the band item starts after the traffic lights and reaches within 20 pt of the window's
    /// trailing edge; Help is centred 21 pt before the window's trailing edge; the search field is where the band's
    /// rules say, or, where Help comes before that, at least 200 pt wide and ending 8 pt before Help; Forward is centred
    /// 25 pt before the field and Back 32 pt before Forward.
    static func placement(_ facts: ShellFacts, windowWidth: Double) -> (Bool, String) {
        guard let band = facts.frame("band"), let field = facts.frame("searchField"), let help = facts.frame("band.help"),
            let back = facts.frame("band.back"), let forward = facts.frame("band.forward"),
            let expected = facts.values["searchExpected"]?.split(separator: ",").compactMap({ Double($0) }), expected.count == 2,
            let rules = facts.values["bandRules"]?.split(separator: ",").compactMap({ Double($0) }), rules.count == 3
        else {
            return (false, "\(Int(windowWidth)): the shell reported no band")
        }
        let filled = band.minX <= 90 && band.maxX >= windowWidth - 20
        let helpPlaced = abs(help.midX - (windowWidth - rules[0])) <= 0.5
        let untrimmed = expected[0] + expected[1] + 8 <= help.minX
        let fieldPlaced = untrimmed
            ? abs(field.minX - expected[0]) <= 0.5 && abs(field.width - expected[1]) <= 0.5
            : field.width >= 200 && field.maxX <= help.minX - 8 + 0.5
        let arrows = abs(forward.midX - (field.minX - rules[1])) <= 0.5 && abs(back.midX - (forward.midX - rules[2])) <= 0.5
        let reading = "\(Int(windowWidth)): band \(band.minX)...\(band.maxX), help centre \(help.midX), field \(field.minX) + \(field.width) "
            + "(rules \(expected[0]) + \(expected[1])), forward centre \(forward.midX), back centre \(back.midX)"
        return (filled && helpPlaced && fieldPlaced && arrows, reading)
    }

    /// B2: along the band's middle (y 20) and near its top (y 9), every point of the band clear of its controls (by
    /// 2 pt) shows the field's colour within ΔE 4, so no platter sits behind the borderless item.
    static func platter(_ capture: GlassCapture, _ facts: ShellFacts) -> ProbeAnswer {
        guard let band = facts.frame("band") else {
            return ProbeAnswer(probe: "B2", passes: false, detail: "the shell reported no band")
        }
        let controls = ["band.back", "band.forward", "searchField", "band.help"].compactMap { facts.frame($0)?.insetBy(dx: -2, dy: -2) }
        var differing: [String] = []
        var sampled = 0
        for (row, colours) in [(20.0, facts.bandRow), (9.0, facts.bandRowTop)] {
            for (index, expected) in colours.enumerated() {
                let x = 60 + Double(index) + 0.5
                guard x > band.minX + 2, x < band.maxX - 2, !controls.contains(where: { $0.minX <= x && x <= $0.maxX }) else {
                    continue
                }
                sampled += 1
                let found = capture.colour(at: CGPoint(x: x, y: row))
                if found.deltaE(to: expected) > GlassItems.sameColour {
                    differing.append("\(Int(x)),\(Int(row))")
                }
            }
        }
        return ProbeAnswer(
            probe: "B2", passes: sampled > 200 && differing.isEmpty,
            detail: "\(sampled) points sampled along the band, \(differing.count) not the field's colour: \(differing.prefix(12).joined(separator: " "))")
    }

    /// B3: the window moved by the drag, its size kept.
    static func drag(before: CGRect, after: ShellFacts, by move: CGSize, at point: CGPoint) -> ProbeAnswer {
        let moved = after.values["screenFrame"].flatMap(frame)
        let holds = moved.map { abs($0.minX - before.minX - move.width) <= 2 && abs($0.minY - before.minY - move.height) <= 2 && $0.size == before.size } ?? false
        return ProbeAnswer(
            probe: "B3", passes: holds && after.values["settled"] == "yes",
            detail: "drag at \(point) by \(move): frame \(before) became \(moved.map { "\($0)" } ?? "unknown")")
    }

    /// B4: the double click did what the person's setting asks of a title bar: Maximize (the default) or Fill zooms the
    /// window, Minimize puts it in the Dock, None leaves it.
    static func doubleClick(before: CGRect, after: ShellFacts, action: String, at point: CGPoint) -> ProbeAnswer {
        let frame = after.values["screenFrame"].flatMap(frame)
        let changed = frame.map { $0 != before } ?? false
        let holds: Bool =
            switch action {
            case "None": !changed && after.values["miniaturized"] == "no"
            case "Minimize": after.values["miniaturized"] == "yes"
            default: changed && after.values["settled"] == "yes"
            }
        return ProbeAnswer(
            probe: "B4", passes: holds,
            detail: "double click at \(point) with the setting \(action): frame \(before) became \(frame.map { "\($0)" } ?? "unknown"), zoomed \(after.values["zoomed"] ?? "?"), miniaturized \(after.values["miniaturized"] ?? "?")")
    }
}
