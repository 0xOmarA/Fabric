import AppKit
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestViews
import FabricUI
import Foundation
import Testing

/// The parts of the harness that read rendered pixels and written sidecars (DESIGN.md 5.4, 5.5): the contrast sampler
/// over a real render, the sidecar's records read back from its file, and the motion recorder over real layers.
@MainActor
@Suite(.scratchDirectory)
struct RenderAuditTests {
    /// The dark-mode text bug: a label whose colour was captured in the light appearance keeps drawing black after the
    /// window turns dark. Every token is right and only the pixels show it, so the sampler flags exactly that label
    /// and not the correct label beside it, which uses the dynamic `labelColor`.
    @Test func contrastSamplerFlagsTheDarkModeTextBug() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        content.addSubview(FixtureWindows.swatch(frame: content.bounds, colour: .windowBackgroundColor))
        let buggy = FixtureWindows.label("Design Review", frame: NSRect(x: 40, y: 400, width: 300, height: 20), colour: FixtureWindows.labelColourCapturedInLight)
        let correct = FixtureWindows.label("Weekend Climbing", frame: NSRect(x: 40, y: 300, width: 300, height: 20), colour: .labelColor)
        content.addSubview(buggy)
        content.addSubview(correct)
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let output = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "text-bug", appearance: .dark)), into: run)

        // Act
        let findings = ContrastSampler.findings(in: output.sidecar, pixels: output.pixels)

        // Assert
        let flagged = findings.compactMap { $0.view.flatMap(output.sidecar.view) }.flatMap(\.textRuns).map(\.text)
        #expect(flagged == ["Design Review"])
        if case .lowContrast(_, let ratio, let required, _, _) = findings.first?.problem {
            #expect(ratio < 2)
            #expect(required == ContrastSampler.smallTextRatio)
        } else {
            Issue.record("the finding is no contrast finding: \(findings)")
        }
    }

    /// D24's exemption: in standard contrast white text on the sent bubble's blue passes although it is below 4.5:1,
    /// and the same pair under Increase Contrast, which exempts nothing, is flagged.
    @Test func contrastSamplerExemptsOnlyD24PairsInStandardContrast() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let bubble = SRGBColour(hex: "#0091FF") ?? SRGBColour(red: 0, green: 0, blue: 1)
        content.addSubview(
            FixtureWindows.swatch(frame: content.bounds, colour: NSColor(srgbRed: bubble.red, green: bubble.green, blue: bubble.blue, alpha: 1)))
        content.addSubview(FixtureWindows.label("On my way", frame: NSRect(x: 40, y: 400, width: 300, height: 20), colour: .white))
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let standard = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "sent", appearance: .dark)), into: run)
        let high = try WindowRenderer.render(
            window, RenderRequest(key: try RenderKey(surface: "fixture", state: "sent", appearance: .dark, contrast: .high), set: .c), into: run)

        // Act
        let standardFindings = ContrastSampler.findings(in: standard.sidecar, pixels: standard.pixels)
        let highFindings = ContrastSampler.findings(in: high.sidecar, pixels: high.pixels)

        // Assert
        #expect(standardFindings.isEmpty, "\(standardFindings)")
        #expect(highFindings.count == 1, "\(highFindings)")
    }

    /// A view of the content view's own over glass (Slack's menu card over the hover bar and the message box, added as
    /// the content view's last subview) stays over it in the critic pass, as on screen: the emulated glass is painted
    /// under it, never over it, so the view keeps its own colour where it covers the glass and beside it, and the glass
    /// it leaves uncovered is still painted.
    @Test func viewOverGlassStaysOverItInTheCriticPass() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        content.addSubview(FixtureWindows.swatch(frame: content.bounds, colour: .white))
        let holder = NSView(frame: content.bounds)
        holder.addSubview(GlassFixtures.capsule(frame: NSRect(x: 100, y: 100, width: 400, height: 40), control: false))
        content.addSubview(holder)
        let card = try #require(SRGBColour(hex: "#E01E5A"))
        content.addSubview(
            FixtureWindows.swatch(frame: NSRect(x: 300, y: 60, width: 300, height: 200), colour: NSColor(srgbRed: card.red, green: card.green, blue: card.blue, alpha: 1)))
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))

        // Act
        let output = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "cover", appearance: .light)), into: run)

        // Assert
        let height = Int(content.bounds.height)
        func isCard(_ x: Int, _ y: Int) -> Bool {
            guard let pixel = output.criticPixels.colour(x: x * WindowRenderer.scale, y: (height - y) * WindowRenderer.scale) else {
                return false
            }
            return abs(pixel.red - card.red) < 0.02 && abs(pixel.green - card.green) < 0.02 && abs(pixel.blue - card.blue) < 0.02
        }
        #expect(isCard(400, 120), "the glass was painted over the card")
        #expect(isCard(550, 200), "the card is missing beside the glass")
        #expect(!isCard(200, 120))
    }

    /// A render's sidecar, read back from its file, records the window, each view's frame in window points from the
    /// top-left, resolved colours in sRGB with their roles, text runs with font, size and colour role, accessibility
    /// role, label and actions, and the next key view; for each glass element its class, style, frame, radius,
    /// container, interactivity (one interactive capsule and one still one, so a snapshot that records either value for
    /// every glass view fails), tint prominence and bezel role (revision 3); and the field's theme, glow count and veil.
    /// `effectIsInteractive` is macOS 27's, the system every design run uses.
    @available(macOS 27.0, *)
    @Test func sidecarRecordsFramesColoursAndLabels() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let fieldState = FieldState(theme: .aubergine, options: .fixed(.standard), keyState: .notKey)
        let fieldView = FieldView(state: fieldState, frame: content.bounds)
        content.addSubview(fieldView)
        let accessory = GlassFixtures.region(.bottomAccessory, frame: NSRect(x: 400, y: 20, width: 600, height: 60))
        let composer = NSGlassEffectContainerView(frame: accessory.bounds)
        let holder = NSView(frame: composer.bounds)
        let field = GlassFixtures.capsule(frame: NSRect(x: 10, y: 10, width: 500, height: 44), control: true)
        field.cornerRadius = 14
        field.style = .clear
        field.effectIsInteractive = true
        holder.addSubview(field)
        let still = GlassFixtures.capsule(frame: NSRect(x: 562, y: 14, width: 32, height: 32), control: true)
        still.effectIsInteractive = false
        holder.addSubview(still)
        holder.addSubview(GlassFixtures.bezel(frame: NSRect(x: 520, y: 14, width: 36, height: 36), prominence: .primary, bezelColor: .systemGreen))
        composer.contentView = holder
        accessory.addSubview(composer)
        content.addSubview(accessory)
        let box = NSBox(frame: NSRect(x: 100, y: 500, width: 200, height: 60))
        box.boxType = .custom
        box.fillColor = .systemBlue
        box.borderWidth = 0
        let name = FixtureWindows.label("Alice Chen", frame: NSRect(x: 100, y: 400, width: 200, height: 18), colour: .labelColor)
        let reply = NSButton(title: "Reply", target: nil, action: nil)
        reply.frame = NSRect(x: 100, y: 300, width: 90, height: 32)
        reply.setAccessibilityLabel("Reply to Alice")
        reply.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Show Replies") { true }])
        let search = NSSearchField(frame: NSRect(x: 100, y: 200, width: 220, height: 28))
        ViewTreeIsland.setNextKeyView(of: search, to: reply)
        for view in [box, name, reply, search] {
            content.addSubview(view)
        }
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let key = try RenderKey(surface: "fixture", state: "sidecar", appearance: .light)
        let output = try WindowRenderer.render(window, RenderRequest(key: key), into: run)
        let expectedBlue = try #require(Self.srgb(.systemBlue, in: .aqua))

        // Act
        let sidecar = try RenderSidecar(json: JSONDocument.parse(Array(try Data(contentsOf: output.sidecarURL))).root)

        // Assert
        #expect(sidecar == output.sidecar)
        #expect(sidecar.render == key)
        #expect(sidecar.scale == 2)
        let boxRecord = try #require(sidecar.views.first { $0.className == "NSBox" })
        #expect(boxRecord.frame == DesignRect(x: 100, y: 340, width: 200, height: 60))
        let fill = try #require(boxRecord.colours.first { $0.slot == .fill })
        #expect(fill.role == "systemBlueColor")
        #expect(fill.colour.deltaE(to: expectedBlue) < 0.5)
        let nameRun = try #require(sidecar.views.flatMap(\.textRuns).first { $0.text == "Alice Chen" })
        #expect(nameRun.size == 13)
        #expect(nameRun.colourRole == "labelColor")
        let replyRecord = try #require(sidecar.views.first { $0.accessibility?.label == "Reply to Alice" })
        #expect(replyRecord.accessibility?.role == "AXButton")
        #expect(replyRecord.accessibility?.actions == ["Show Replies"])
        #expect(replyRecord.frame == DesignRect(x: 100, y: 568, width: 90, height: 32))
        let searchRecord = try #require(sidecar.views.first { $0.className == "NSSearchField" })
        #expect(searchRecord.nextKeyView == replyRecord.id)
        let container = try #require(sidecar.views.first { $0.glass == .container })
        let glass = try #require(sidecar.views.first { if case .effectView = $0.glass { true } else { false } })
        #expect(glass.className == "NSGlassEffectView")
        #expect(glass.glass == .effectView(style: "clear"))
        #expect(glass.frame == DesignRect(x: 410, y: 826, width: 500, height: 44))
        #expect(glass.glassFacts?.cornerRadius == 14)
        #expect(glass.glassFacts?.container == container.id)
        #expect(glass.glassFacts?.tintColour == nil)
        #expect(glass.glassFacts?.interactivity == .interactive)
        let stillRecord = try #require(sidecar.views.first { $0.frame == DesignRect(x: 962, y: 834, width: 32, height: 32) })
        #expect(stillRecord.glass == .effectView(style: "regular"))
        #expect(stillRecord.glassFacts?.interactivity == .passive)
        let send = try #require(sidecar.views.first { $0.glass == .bezel })
        #expect(send.glassFacts?.tintProminence == .primary)
        #expect(send.glassFacts?.bezelRole == "systemGreenColor")
        #expect(send.glassFacts?.container == container.id)
        #expect(sidecar.field == SidecarField(theme: FabricTheme.aubergine.name, glows: fieldView.painter.lifts.count, veil: .on))
    }

    /// With Reduce Motion on, the recorder sees a following bubble gain only an opacity animation and following typing
    /// dots gain none, so the audit passes; a bubble and dots that ignore Reduce Motion are seen moving, scaling and
    /// pulsing, and the audit flags each of those animations.
    @Test func motionRecorderSeesOnlyOpacityUnderReduceMotion() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let bubble = ArrivingBubbleFixture(frame: NSRect(x: 40, y: 100, width: 200, height: 32), behaviour: .followsReduceMotion)
        let dots = TypingDotsFixture(frame: NSRect(x: 40, y: 200, width: 60, height: 24), behaviour: .followsReduceMotion)
        let faultyBubble = ArrivingBubbleFixture(frame: NSRect(x: 300, y: 100, width: 200, height: 32), behaviour: .ignoresReduceMotion)
        let faultyDots = TypingDotsFixture(frame: NSRect(x: 300, y: 200, width: 60, height: 24), behaviour: .ignoresReduceMotion)
        for view in [bubble, dots, faultyBubble, faultyDots] {
            content.addSubview(view)
        }
        let key = try RenderKey(surface: "fixture", state: "motion", appearance: .dark)

        // Act
        let following = MotionLog(
            render: key,
            steps: [
                MotionRecorder.record(step: "receive", kind: .moving, expected: ["position.y"], under: bubble) { bubble.arrive(reduceMotion: .on) },
                MotionRecorder.record(step: "typing", kind: .typing, expected: ["opacity"], under: dots) { dots.start(reduceMotion: .on) },
            ])
        let faulty = MotionLog(
            render: key,
            steps: [
                MotionRecorder.record(step: "receive", kind: .moving, expected: ["position.y"], under: faultyBubble) {
                    faultyBubble.arrive(reduceMotion: .on)
                },
                MotionRecorder.record(step: "typing", kind: .typing, expected: ["opacity"], under: faultyDots) { faultyDots.start(reduceMotion: .on) },
            ])

        // Assert
        #expect(following.steps.map { $0.animations.map(\.keyPath) } == [["opacity"], []])
        #expect(MotionAudit.findings(in: following, reduceMotion: .on).isEmpty)
        let flagged = MotionAudit.findings(in: faulty, reduceMotion: .on).map(\.problem)
        #expect(flagged.contains(.motionUnderReduceMotion(step: "receive", layer: "FabricDesignTests.ArrivingBubbleFixture[0]", keyPath: "position.y")))
        #expect(flagged.filter { if case .motionUnderReduceMotion("typing", _, _) = $0 { true } else { false } }.count == 6, "\(flagged)")
    }

    /// With Reduce Motion off, a step whose expected animation never appears is flagged, so a recorder that sees
    /// nothing cannot pass a surface whose motion is gone.
    @Test func motionAuditFlagsMissingMotionWithReduceMotionOff() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let bubble = ArrivingBubbleFixture(frame: NSRect(x: 40, y: 100, width: 200, height: 32), behaviour: .followsReduceMotion)
        content.addSubview(bubble)
        let key = try RenderKey(surface: "fixture", state: "motion", appearance: .dark)

        // Act
        let moving = MotionLog(
            render: key,
            steps: [MotionRecorder.record(step: "receive", kind: .moving, expected: ["position.y"], under: bubble) { bubble.arrive(reduceMotion: .off) }])
        let still = MotionLog(render: key, steps: [MotionRecorder.record(step: "receive", kind: .moving, expected: ["position.y"], under: bubble) {}])

        // Assert
        #expect(MotionAudit.findings(in: moving, reduceMotion: .off).isEmpty)
        #expect(MotionAudit.findings(in: still, reduceMotion: .off).map(\.problem) == [.motionMissing(step: "receive", keyPath: "position.y")])
    }

    /// The matrix's accessibility audit leaves out exactly the system parts the VoiceOver sweep leaves out (one filter,
    /// FabricUI's `AccessibilityAudit.isSystemPart`): the traffic lights, the toolbar's item viewers and a scroller's
    /// arrows and pages, so a main-window render reports none of them; a finding about Fabric's own control stays.
    @Test func renderAccessibilityLeavesOutTheSweepsSystemParts() {
        // Arrange
        let parts = ["_NSThemeCloseWidget[0]", "NSToolbarItemViewer[2]", "NSThemeWidget[1]", "NSAccessibilityScrollerPart[0]"]
        let system = parts.map { FabricUI.AuditFinding.missingLabel(path: ["NSThemeFrame", $0], role: "AXButton") }
        let own = FabricUI.AuditFinding.missingLabel(path: ["FieldView", "NSButton[3]"], role: "AXButton")

        // Act
        let left = system.filter { !RenderAccessibility.isSystemWidget($0) }

        // Assert
        #expect(left.isEmpty, "\(left)")
        #expect(!RenderAccessibility.isSystemWidget(own))
        #expect(parts.allSatisfy { FabricUI.AccessibilityAudit.isSystemPart(named: $0) })
    }

    /// `colour` resolved in the appearance `name`, in sRGB.
    static func srgb(_ colour: NSColor, in name: NSAppearance.Name) -> SRGBColour? {
        guard let appearance = NSAppearance(named: name) else {
            return nil
        }
        return Resolved.record(colour, slot: .fill, in: appearance)?.colour
    }

    /// Glass whose width ends in half a point (the message box beside the profile panel is 531.5 pt wide) keeps its
    /// content in the critic pass: its content's snapshot is taken at 2x as any other is, never refused for the half
    /// pixel, so the platter is never painted empty over the box. The red swatch's centre lies at x 400 + 20 + 40 + 100
    /// and, from the top, 900 - (20 + 10 + 20 + 30), at 2x.
    @Test func glassHalfAPointWideKeepsItsContent() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let accessory = GlassFixtures.region(.bottomAccessory, frame: NSRect(x: 400, y: 20, width: 600, height: 120))
        let container = NSGlassEffectContainerView(frame: accessory.bounds)
        let holder = NSView(frame: container.bounds)
        let glass = GlassFixtures.capsule(frame: NSRect(x: 20, y: 10, width: 531.5, height: 100), control: true)
        glass.cornerRadius = 8
        let swatch = FixtureWindows.swatch(frame: NSRect(x: 40, y: 20, width: 200, height: 60), colour: .systemRed)
        glass.contentView?.addSubview(swatch)
        holder.addSubview(glass)
        container.contentView = holder
        accessory.addSubview(container)
        content.addSubview(accessory)
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let key = try RenderKey(surface: "fixture", state: "half-point-glass", appearance: .light)
        let red = try #require(Self.srgb(.systemRed, in: .aqua))

        // Act
        let output = try WindowRenderer.render(window, RenderRequest(key: key), into: run)

        // Assert
        let pixels = output.criticPixels
        let centre = try #require(pixels.colour(x: 560 * pixels.scale, y: 820 * pixels.scale))
        #expect(centre.deltaE(to: red) < 3, "\(centre)")
    }
}
