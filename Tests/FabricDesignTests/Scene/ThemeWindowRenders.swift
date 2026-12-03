import AppKit
import FabricAppRole
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The theme renders, run in a process of their own (`ThemeChild`): they switch the process's running theme, which every
/// drawing of the process reads, so beside or before any other design suite they changed that suite's pictures. This
/// process's own theme stays Aubergine, unchanged, however the child's renders went.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThemeWindowRenders {
    /// The child runs both theme renders and passes; this process's running theme never changed while it ran.
    @Test func theThemeRendersRunInAProcessOfTheirOwn() async throws {
        // Arrange
        let changes = RunningTheme.shared.changes

        // Act
        let child = try await ThemeChild.run()

        // Assert
        #expect(child.status == 0, "\(child.summary)\n\(child.log.suffix(4000))")
        #expect(child.log.contains("twoMadeUpThemesDrawTheWholeWindow") && child.log.contains("aChosenThemeRedrawsEveryOpenWindowInPlace"), "\(child.summary)")
        #expect(RunningTheme.shared.changes == changes && RunningTheme.shared.theme == .aubergine)
    }
}

/// A theme brought in through Settings › Appearance in the composed app (DESIGN.md 2.7.6): the main window with Design
/// Review open, rendered under Aubergine and under the made-up example theme Harbour (`Tests/FabricDesignTests/Fixtures/
/// harbour.json`) in light and dark, and under Increase Contrast. The suite opts in to the process-wide
/// running theme so it exercises live redraw, so it runs only in the child `ThemeWindowRenders` starts and does
/// nothing in an ordinary run. Ordinary design scenes keep their own theme store when they launch.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThemeWindowRendersChild {
    /// The example theme's file.
    static var harbour: [UInt8] {
        get throws {
            try example("harbour")
        }
    }

    /// The bytes of the made-up example theme `name` (`Tests/FabricDesignTests/Fixtures/<name>.json`).
    static func example(_ name: String) throws -> [UInt8] {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return [UInt8](try Data(contentsOf: root.appending(path: "Tests/FabricDesignTests/Fixtures/\(name).json")))
    }

    /// The whole main window with Design Review open under two made-up themes, Harbour (the frame and the list) and
    /// Meadow (the frame, the list and the card's content colours), in light and dark, beside Aubergine: every shown
    /// view keeps its frame (a light render against the light render taken just before its switch, a dark one against
    /// Aubergine's dark); the field takes each theme's hue; and under Meadow the conversation card is Meadow's card
    /// colour, so the content roles reach the window (piece 3 of R11). Launching a second offscreen scene between
    /// Meadow's renders must leave the running theme selected by this window in place.
    /// The scene chooses its themes on the process's running theme; every later render of the process reads Aubergine.
    @Test(.enabled(if: ThemeChild.isChild)) func twoMadeUpThemesDrawTheWholeWindow() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "themes-whole")
        let files = [("harbour", try Self.example("harbour")), ("meadow", try Self.example("meadow"))]
        defer { RunningTheme.shared.switchTo(.aubergine, windows: []) }

        // Act
        let run = try await DesignScene.run(seeding: AssembledWindowRenders.parts, runningTheme: .shared) { scene, corpus in
            let designReview = try #require(corpus.manifest.rooms[.designReview])
            let controller = try #require(scene.composition.window)
            await scene.show(designReview, in: corpus.session)
            try await scene.settle("design-review's message box") { controller.pane.composer != nil }
            var renders: [String: [String: RenderOutput]] = ["aubergine": try await Self.renderBoth("whole-aubergine", in: scene, into: folder)]
            var before: [String: RenderOutput] = [:]
            for (name, file) in files {
                before[name] = try await Self.render("whole-before-\(name)", .light, in: scene, into: folder)
                await scene.operate("scene.importTheme") {
                    controller.themes.model.review(file, file: "\(name).json")
                }
                await scene.rest()
                try #require(controller.themes.model.chosenListing?.theme.name.lowercased() == name, "\(name) was not kept and chosen")
                let light = try await Self.render("whole-\(name)", .light, in: scene, into: folder)
                if name == "meadow" {
                    _ = try await DesignScene.run(cloning: .signedIn) { _, _ in }
                }
                renders[name] = ["light": light, "dark": try await Self.render("whole-\(name)", .dark, in: scene, into: folder)]
            }
            renders["before"] = before
            return renders
        }

        // Assert
        let renders = run.value
        for appearance in ["light", "dark"] {
            let plum = try #require(renders["aubergine"]?[appearance], "Aubergine in \(appearance)")
            for (name, hues) in [("harbour", 200.0...265.0), ("meadow", 120.0...175.0)] {
                let theme = try #require(renders[name]?[appearance], "\(name) in \(appearance)")
                let reference = try appearance == "light" ? #require(renders["before"]?[name], "light before \(name)") : plum
                let moved = Self.differences(Self.layout(of: reference.sidecar), Self.layout(of: theme.sidecar))
                #expect(moved.isEmpty, "\(name) in \(appearance): a view moved, resized, appeared or hid: \(moved)")
                let hue = try #require(Self.fieldHue(in: theme))
                #expect(hues.contains(hue), "\(name) in \(appearance): the field's hue is \(hue)")
            }
            let meadow = try #require(renders["meadow"]?[appearance], "Meadow in \(appearance)")
            let card = try #require(Self.colour(in: meadow, at: CGPoint(x: 1300, y: 330)))
            let expected = appearance == "light" ? SRGBValue(hex: 0xFFFEF9) : SRGBValue(hex: 0x171C18)
            #expect(card.deltaE(to: expected) < 1, "Meadow's card in \(appearance) is \(ThemeColourText.text(card))")
        }
    }

    /// The main window in light and dark as state `state`, keyed "light" and "dark".
    static func renderBoth(_ state: String, in scene: DesignScene, into folder: RenderRunFolder) async throws -> [String: RenderOutput] {
        ["light": try await render(state, .light, in: scene, into: folder), "dark": try await render(state, .dark, in: scene, into: folder)]
    }

    /// The colour of a render at `point`, in window points.
    static func colour(in output: RenderOutput, at point: CGPoint) -> SRGBValue? {
        let scale = output.pixels.scale
        guard let pixel = output.pixels.colour(x: Int(point.x) * scale, y: Int(point.y) * scale) else {
            return nil
        }
        return SRGBValue(red: CGFloat(pixel.red), green: CGFloat(pixel.green), blue: CGFloat(pixel.blue))
    }

    /// Choosing Harbour in Appearance, with Design Review open and Settings open beside the main window, redraws every
    /// open window in place: the same windows stay open at the same frames, every view of the main window keeps its
    /// frame and visibility in light and in dark, the field takes Harbour's blue where Aubergine's plum was, and the
    /// renders differ. Under Increase Contrast the window is pixel for pixel Aubergine's high-contrast window, but for the
    /// two views an offscreen window cannot draw high-contrast (`standardOnlyOffscreen`); turning it off brings Harbour
    /// back unchanged, and choosing Aubergine again draws Aubergine's window pixel for pixel.
    /// A failure before the scene chooses Aubergine again must not leave Harbour to the process's later renders.
    /// The scene fixes the scroller style so AppKit's offscreen gutter changes cannot affect the palette comparison.
    @Test(.enabled(if: ThemeChild.isChild)) func aChosenThemeRedrawsEveryOpenWindowInPlace() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "themes")
        let file = try Self.harbour
        defer { RunningTheme.shared.switchTo(.aubergine, windows: []) }

        // Act
        let run = try await DesignScene.run(seeding: AssembledWindowRenders.parts, runningTheme: .shared) { scene, corpus in
            let designReview = try #require(corpus.manifest.rooms[.designReview])
            let controller = try #require(scene.composition.window)
            await scene.show(designReview, in: corpus.session)
            try await scene.settle("design-review's message box") { controller.pane.composer != nil }
            controller.timeline.scrollView.scrollerStyle = .overlay
            let settings = try await SettingsRenders.open(.appearance, in: scene)
            let main = try #require(scene.window)

            let aubergine = try await Self.renderStates("aubergine", in: scene, into: folder)
            let before = Self.state(of: [main, settings], in: scene)
            await scene.operate("scene.importTheme") {
                controller.themes.model.review(file, file: "harbour.json")
            }
            await scene.rest()
            let chosen = controller.themes.model.chosenListing?.theme.name
            let during = Self.state(of: [main, settings], in: scene)
            let harbour = try await Self.renderStates("harbour", in: scene, into: folder)
            let settingsKey = try RenderKey(surface: "s24", state: "appearance-harbour", appearance: .light)
            let settingsRender = try await scene.render(RenderRequest(key: settingsKey), of: settings, into: folder)
            let harbourAgain = try await Self.render("harbour-again", .light, in: scene, into: folder)
            let beforeAubergine = Self.state(of: [main, settings], in: scene)
            await scene.operate("scene.chooseAubergine") {
                controller.themes.model.choose(index: 0)
            }
            await scene.rest()
            let after = Self.state(of: [main, settings], in: scene)
            let aubergineAgain = try await Self.render("aubergine-again", .light, in: scene, into: folder)
            return ThemeWindowRun(
                aubergine: aubergine, harbour: harbour, harbourAgain: harbourAgain, aubergineAgain: aubergineAgain, settings: settingsRender,
                chosen: chosen, windows: [before, during, beforeAubergine, after])
        }

        // Assert
        let renders = run.value
        #expect(renders.chosen == "Harbour")
        let first = try checked(0, of: renders.windows, "the windows before the theme"), second = try checked(1, of: renders.windows, "the windows under the theme")
        let third = try checked(2, of: renders.windows, "the windows before going back"), fourth = try checked(3, of: renders.windows, "the windows after going back")
        #expect(first == second && third == fourth, "\(renders.windows)")
        #expect(first.count == 2 && first.allSatisfy { $0.hasSuffix("open") })
        for name in ["light", "dark"] {
            let plum = try #require(renders.aubergine[name]), blue = try #require(renders.harbour[name])
            let moved = Self.differences(Self.layout(of: plum.sidecar), Self.layout(of: blue.sidecar))
            #expect(moved.isEmpty, "\(name): a view moved, resized, appeared or hid: \(moved)")
            #expect(plum.pixels != blue.pixels, "\(name): the theme changed no pixel")
            let plumHue = try #require(Self.fieldHue(in: plum)), blueHue = try #require(Self.fieldHue(in: blue))
            #expect(plumHue > 290 && plumHue < 345, "\(name): Aubergine's field hue \(plumHue)")
            #expect(blueHue > 200 && blueHue < 265, "\(name): Harbour's field hue \(blueHue)")
        }
        let plumHigh = try #require(renders.aubergine["light-high"]), blueHigh = try #require(renders.harbour["light-high"])
        let offscreenOnly = Self.standardOnlyOffscreen(in: plumHigh.sidecar)
        let highDiffers = Self.changed(plumHigh.pixels, blueHigh.pixels, outside: offscreenOnly)
        #expect(offscreenOnly.count == 2, "\(offscreenOnly)")
        #expect(highDiffers.hasPrefix("0 pixels"), "Increase Contrast shows Harbour's colours instead of Fabric's own: \(highDiffers)")
        #expect(renders.harbourAgain.pixels == renders.harbour["light"]?.pixels, "Harbour did not come back unchanged after Increase Contrast")
        #expect(renders.aubergineAgain.pixels == renders.aubergine["light"]?.pixels, "choosing Aubergine again does not draw Aubergine's window")
        #expect(FileManager.default.fileExists(atPath: renders.settings.png.path(percentEncoded: false)))
    }

    /// The main window and Settings, each by identity with its frame and whether the composition still holds it as the
    /// main window or the Settings window.
    static func state(of windows: [NSWindow], in scene: DesignScene) -> [String] {
        let held = [scene.window, scene.composition.window?.settings?.window].compactMap { $0 }.map(ObjectIdentifier.init)
        return windows.map { window in "\(ObjectIdentifier(window)) \(window.frame) " + (held.contains(ObjectIdentifier(window)) ? "open" : "closed") }
    }

    /// Every shown view of a render with its class and frame, in the sidecar's order: equal lists mean nothing a person
    /// sees moved, resized, appeared or hid. Hidden views are left out: a hidden composer row is laid out at the window's
    /// width whenever layout runs, which a person never sees. So are AppKit's private window buttons (`windowChrome`),
    /// which load the zoom button's hover menu as a remote view of their own whenever AppKit gets to it.
    static func layout(of sidecar: RenderSidecar) -> [String] {
        sidecar.views.filter { $0.visibility == .shown && !windowChrome($0) }.map { "\($0.className) \($0.frame)" }
    }

    /// Whether `view` is a private part of AppKit's window frame: the title bar's decoration and the window buttons'
    /// widgets and their remote views.
    static func windowChrome(_ view: SidecarView) -> Bool {
        guard case .system = view.origin else {
            return false
        }
        let name = view.className
        return name.hasPrefix("_NS") || name.hasPrefix("NSThemeWidget") || name == "NSRemoteView" || name.contains("ThemeWidgetView")
    }

    /// The views of a render that take their colours from the drawing appearance alone: the band's search field and the
    /// selected row. An offscreen window cannot take a high-contrast appearance, so in a render they draw their standard
    /// values under Increase Contrast whatever the theme (Aubergine's pill shows #FAEDFF, not its #FFFFFF); in the
    /// running app the window's appearance is the high-contrast one and they draw Fabric's own values.
    static func standardOnlyOffscreen(in sidecar: RenderSidecar) -> [DesignRect] {
        sidecar.views.filter { $0.visibility == .shown && ($0.identifier == "fabric.toolbar.search" || $0.row == .selected) }.map(\.frame)
    }

    /// The entries of two layouts that differ, by place, at most ten: what moved, resized, appeared or hid.
    static func differences(_ one: [String], _ other: [String]) -> [String] {
        let pairs = (0..<max(one.count, other.count)).filter { $0 >= one.count || $0 >= other.count || one[$0] != other[$0] }
        return pairs.prefix(10).map { index in
            "\(index): \(index < one.count ? one[index] : "none") → \(index < other.count ? other[index] : "none")"
        } + (one.count == other.count ? [] : ["\(one.count) views → \(other.count)"])
    }

    /// How many pixels of two renders differ outside `excluded` (frames in points) and the box, in pixels, that holds them.
    static func changed(_ one: RenderPixels, _ other: RenderPixels, outside excluded: [DesignRect] = []) -> String {
        guard one.width == other.width, one.height == other.height else {
            return "sizes differ"
        }
        let scale = Double(one.scale)
        let inside = { (x: Int, y: Int) in
            excluded.contains { rect in
                let px = Double(x) / scale, py = Double(y) / scale
                return px >= rect.x && px < rect.x + rect.width && py >= rect.y && py < rect.y + rect.height
            }
        }
        var count = 0, minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<one.height {
            for x in 0..<one.width where one.colour(x: x, y: y) != other.colour(x: x, y: y) && !inside(x, y) {
                count += 1
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        return "\(count) pixels in x \(minX)...\(maxX), y \(minY)...\(maxY) at scale \(one.scale)"
    }

    /// The OKLCH hue of the field 4 pt in from the window's leading edge, a third of the way down: the rail's ground.
    static func fieldHue(in output: RenderOutput) -> Double? {
        let scale = output.pixels.scale
        guard let pixel = output.pixels.colour(x: 4 * scale, y: output.pixels.height / 3) else {
            return nil
        }
        return Double(SRGBValue(red: CGFloat(pixel.red), green: CGFloat(pixel.green), blue: CGFloat(pixel.blue)).oklch.hue)
    }

    /// The main window as `theme` draws it: light, dark and light under Increase Contrast, keyed by those names.
    static func renderStates(_ theme: String, in scene: DesignScene, into folder: RenderRunFolder) async throws -> [String: RenderOutput] {
        [
            "light": try await render(theme, .light, in: scene, into: folder),
            "dark": try await render(theme, .dark, in: scene, into: folder),
            "light-high": try await render(theme, .light, contrast: .high, in: scene, into: folder),
        ]
    }

    /// One render of the main window as state `theme`.
    static func render(
        _ theme: String, _ appearance: FabricTestHarness.DesignAppearance, contrast: DesignContrast = .standard, in scene: DesignScene,
        into folder: RenderRunFolder
    ) async throws -> RenderOutput {
        try await ShellRenders.appear(appearance, contrast: contrast, in: scene)
        let key = try RenderKey(surface: "s3", state: "theme-\(theme)", appearance: appearance, contrast: contrast)
        return try await scene.render(RenderRequest(key: key), into: folder)
    }
}

/// What the theme renders produced.
struct ThemeWindowRun {
    /// Aubergine's renders by state.
    let aubergine: [String: RenderOutput]
    /// Harbour's renders by state.
    let harbour: [String: RenderOutput]
    /// Harbour in light after Increase Contrast was turned off.
    let harbourAgain: RenderOutput
    /// Aubergine in light after it was chosen again.
    let aubergineAgain: RenderOutput
    /// Settings › Appearance with Harbour chosen.
    let settings: RenderOutput
    /// The chosen theme's name after the import.
    let chosen: String?
    /// The open windows before the import, after it, and after Aubergine was chosen again.
    let windows: [[String]]
}
