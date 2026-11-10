import AppKit
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Revision 3's audits of DESIGN.md 5.5 over real AppKit windows, each planting the mistake it exists to catch beside
/// the correct form (5.1 "Proven"): `GlassTintAudit`, `MaterialAudit`, `ScrollEdgeAudit`, `cardsCarryTheirSeparation`
/// and `ThemeDriftCheck` (the field, the list pane and the selected row).
@MainActor
@Suite(.scratchDirectory)
struct GlassRulesAuditTests {
    /// Send tinted green in the composer's bottom accessory passes; a second tinted bezel there, a tinted bezel in the
    /// header's capsules and a glass view with `tintColor` set are flagged, and Send still tinted in a render of the window
    /// not key is flagged too.
    @Test func glassTintAuditFlagsTintsOutsideTheTintColumn() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let accessory = GlassFixtures.region(.bottomAccessory, frame: NSRect(x: 0, y: 0, width: 700, height: 60))
        let composer = NSGlassEffectContainerView(frame: accessory.bounds)
        let holder = NSView(frame: composer.bounds)
        holder.addSubview(GlassFixtures.capsule(frame: NSRect(x: 50, y: 11, width: 560, height: 36), control: true))
        holder.addSubview(GlassFixtures.bezel(frame: NSRect(x: 620, y: 11, width: 36, height: 36), prominence: .primary, bezelColor: .systemGreen))
        holder.addSubview(GlassFixtures.bezel(frame: NSRect(x: 660, y: 11, width: 36, height: 36), prominence: .primary, bezelColor: .systemGreen))
        composer.contentView = holder
        accessory.addSubview(composer)
        let header = GlassFixtures.region(.headerCapsules, frame: NSRect(x: 800, y: 500, width: 200, height: 40))
        header.addSubview(GlassFixtures.bezel(frame: NSRect(x: 0, y: 0, width: 36, height: 28), prominence: .secondary, bezelColor: .systemRed))
        let pills = GlassFixtures.region(.floatingControls, frame: NSRect(x: 800, y: 400, width: 200, height: 40))
        let tinted = GlassFixtures.capsule(frame: NSRect(x: 0, y: 0, width: 120, height: 28), control: true)
        tinted.tintColor = .systemPurple
        pills.addSubview(tinted)
        for view in [accessory, header, pills] {
            content.addSubview(view)
        }
        let key = try RenderKey(surface: "fixture", state: "tints", appearance: .light)

        // Act
        let sidecar = StructureAuditTests.sidecar(of: window, key: key)
        let keyFindings = GlassTintAudit.findings(in: sidecar)
        let notKeyFindings = GlassTintAudit.findings(in: Self.notKey(sidecar))

        // Assert
        #expect(
            keyFindings.map(\.problem) == [
                .secondTintInArea(className: "NSButton", region: .bottomAccessory), .tintOutsideTintColumn(className: "NSButton", region: .headerCapsules),
                .glassTintColour(className: "NSGlassEffectView"),
            ], "\(keyFindings)")
        #expect(notKeyFindings.map(\.problem).filter { $0 == .tintWhileNotKey(className: "NSButton") }.count == 2, "\(notKeyFindings)")
    }

    /// Fabric's own `NSVisualEffectView` subclass, AppKit's material with no wash over it, a view asking for vibrancy
    /// under the list pane, a shadow on a glass capsule, a border on the view between a capsule and its container and a
    /// translucent layer over the whole window are each flagged; a plain glass capsule in its container is not.
    @Test func materialAuditFlagsMaterialsVibrancyAndEffectsOnGlass() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        content.addSubview(FabricMaterialFixture(frame: NSRect(x: 20, y: 20, width: 100, height: 100)))
        content.addSubview(NSVisualEffectView(frame: NSRect(x: 140, y: 20, width: 100, height: 100)))
        let list = GlassFixtures.region(.listPane, frame: NSRect(x: 260, y: 20, width: 200, height: 300))
        list.addSubview(VibrantFixtureView(frame: NSRect(x: 0, y: 0, width: 200, height: 28)))
        content.addSubview(list)
        let accessory = GlassFixtures.region(.bottomAccessory, frame: NSRect(x: 500, y: 20, width: 600, height: 60))
        let container = NSGlassEffectContainerView(frame: accessory.bounds)
        let wrapper = NSView(frame: container.bounds)
        wrapper.wantsLayer = true
        wrapper.layer?.borderWidth = 1
        let shadowed = GlassFixtures.capsule(frame: NSRect(x: 10, y: 10, width: 300, height: 36), control: true)
        shadowed.wantsLayer = true
        shadowed.layer?.shadowOpacity = 0.3
        shadowed.layer?.shadowColor = NSColor.black.cgColor
        wrapper.addSubview(shadowed)
        container.contentView = wrapper
        accessory.addSubview(container)
        content.addSubview(accessory)
        let veil = NSView(frame: content.bounds)
        veil.wantsLayer = true
        veil.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.4).cgColor
        content.addSubview(veil)
        let key = try RenderKey(surface: "fixture", state: "materials", appearance: .dark)

        // Act
        let findings = MaterialAudit.findings(in: StructureAuditTests.sidecar(of: window, key: key))

        // Assert
        #expect(
            findings.map(\.problem) == [
                .fabricMaterial(className: "FabricDesignTests.FabricMaterialFixture"), .uncoveredMaterial(className: "NSVisualEffectView"),
                .vibrancyUnderListPane(className: "FabricDesignTests.VibrantFixtureView"), .effectOnGlass(className: "NSGlassEffectView", effect: .shadow),
                .effectOnGlass(className: "NSView", effect: .border), .translucentFullAreaLayer(className: "NSView"),
            ], "\(findings)")
    }

    /// The conversation header's accessory left at the soft style is flagged as needing 2.9.8's hard edge, the
    /// composer's accessory at the automatic style passes, and the render forces the edges hard only while it draws:
    /// the header's accessory is soft again afterwards. `preferredScrollEdgeEffectStyle` is macOS 26.1 API (2.9.8).
    @available(macOS 26.1, *)
    @Test func scrollEdgeAuditFlagsEdgesOffTheTable() throws {
        // Arrange
        let window = FixtureWindows.make()
        let split = NSSplitViewController()
        let pane = NSViewController()
        pane.view = NSView(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        let item = NSSplitViewItem(viewController: pane)
        split.addSplitViewItem(item)
        let header = NSSplitViewItemAccessoryViewController()
        header.view = GlassFixtures.region(.conversationHeader, frame: NSRect(x: 0, y: 0, width: 1440, height: 78))
        header.preferredScrollEdgeEffectStyle = .soft
        let composer = NSSplitViewItemAccessoryViewController()
        composer.view = GlassFixtures.region(.bottomAccessory, frame: NSRect(x: 0, y: 0, width: 1440, height: 60))
        composer.preferredScrollEdgeEffectStyle = .automatic
        item.addTopAlignedAccessoryViewController(header)
        item.addBottomAlignedAccessoryViewController(composer)
        window.contentViewController = split
        window.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 900), display: false)
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let output = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "edges", appearance: .light)), into: run)

        // Act
        let findings = ScrollEdgeAudit.findings(in: output.sidecar)

        // Assert
        #expect(output.sidecar.scrollEdges.map(\.style) == [.soft, .automatic], "\(output.sidecar.scrollEdges)")
        #expect(
            findings.map(\.problem) == [
                .scrollEdgeStyle(accessory: "NSSplitViewItemAccessoryViewController", region: .conversationHeader, found: .soft, expected: .hard)
            ], "\(findings)")
        #expect(header.preferredScrollEdgeEffectStyle == .soft)
    }

    /// C30's card in Slack's container carries its separation in dark (the rim) and Increase Contrast (the edge), and
    /// needs none in light, so it passes in each; a view naming the `card` region with none of them is flagged in dark
    /// and Increase Contrast for exactly the role that appearance needs.
    @Test func cardSeparationCheckFlagsCardsWithoutTheirSeparation() throws {
        // Arrange
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let cases: [(RenderKey, ContrastSetting)] = [
            (try RenderKey(surface: "fixture", state: "cards", appearance: .light), .standard),
            (try RenderKey(surface: "fixture", state: "cards", appearance: .dark), .standard),
            (try RenderKey(surface: "fixture", state: "cards", appearance: .dark, contrast: .high), .increased),
        ]
        var outputs: [RenderOutput] = []
        for (key, contrast) in cases {
            let window = FixtureWindows.make()
            let content = try #require(window.contentView)
            let card = FloatingCardView(options: .fixed(DisplayOptions(contrast: contrast)), frame: NSRect(x: 100, y: 100, width: 600, height: 500))
            content.addSubview(card)
            content.addSubview(GlassFixtures.region(.card, frame: NSRect(x: 800, y: 100, width: 400, height: 500)))
            outputs.append(try WindowRenderer.render(window, RenderRequest(key: key, set: contrast == .increased ? .c : .a), into: run))
        }

        // Act
        let findings = outputs.map { CardSeparationAudit.findings(in: $0.sidecar, roles: CardRoles.values) }

        // Assert
        #expect(
            findings.map { $0.map(\.problem) } == [
                [],
                [.cardWithoutSeparation(className: "NSView", missing: "cardRim")],
                [.cardWithoutSeparation(className: "NSView", missing: "cardEdge")],
            ], "\(findings)")
    }

    /// The Aubergine field rendered in light and dark lies inside 2.6.13's limits; the same renders with a block of the
    /// first renders' orchid glow (#E880D6) planted in the band are flagged, in dark by hue (2.6.13 rejects the orchid by
    /// its hue there) and in light by the ceilings its hue escapes.
    @Test func themeDriftCheckFlagsPinkPixels() throws {
        // Arrange
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        var outputs: [RenderOutput] = []
        for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
            let window = FixtureWindows.make()
            let state = FieldState(options: .fixed(.standard))
            let field = FieldView(state: state, frame: try #require(window.contentView).bounds)
            window.contentView = field
            outputs.append(try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "field", appearance: appearance)), into: run))
        }
        let orchid = try #require(SRGBColour(hex: "#E880D6"))

        // Act
        let clean = outputs.map { ThemeDriftCheck.findings(in: $0.sidecar, pixels: $0.pixels) }
        let planted = outputs.map { output in
            ThemeDriftCheck.findings(in: output.sidecar, pixels: Self.paint(orchid, in: DesignRect(x: 300, y: 4, width: 40, height: 30), over: output.pixels))
        }

        // Assert
        let cleanCount = clean.map(\.count).reduce(0, +)
        #expect(cleanCount == 0, "\(clean)")
        #expect(outputs.allSatisfy { $0.sidecar.field?.theme == FabricTheme.aubergine.name }, "\(outputs.map(\.sidecar.field))")
        let reasons = planted.map { findings in
            findings.compactMap { finding -> [String]? in
                if case .themeDrift("field", _, let reasons) = finding.problem { reasons } else { nil }
            }
        }
        #expect(reasons.map(\.count) == [1, 1], "\(planted)")
        #expect(reasons.last?.first?.contains("hue") == true, "\(planted)")
    }

    /// A selected list row whose pill is a fill view of its own, drawn on top of the row: in dark with Slack's selection
    /// (#7D3886, the theme's `listSelected`) it lies inside 2.6.13's limits; with the first renders' #8A3F96 it is flagged
    /// for the selected row by the ceilings it passes, not by its hue, which sits inside the band (principle 14).
    @Test func themeDriftCheckJudgesTheSelectedRowDrawnAsItsOwnView() throws {
        // Arrange
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let slack = FabricColor.resolved(.listSelected, in: FabricUI.DesignAppearance.dark)
        let fills = [NSColor(srgbRed: CGFloat(slack.red), green: CGFloat(slack.green), blue: CGFloat(slack.blue), alpha: 1), Self.nsColour(hex: 0x8A3F96)]
        var outputs: [RenderOutput] = []
        for (index, fill) in fills.enumerated() {
            let window = FixtureWindows.make()
            let content = try #require(window.contentView)
            let wash = FabricColor.resolved(.listWashOpaque, in: FabricUI.DesignAppearance.dark)
            let pane = FixtureWindows.swatch(
                frame: NSRect(x: 72, y: 0, width: 260, height: content.bounds.height),
                colour: NSColor(srgbRed: CGFloat(wash.red), green: CGFloat(wash.green), blue: CGFloat(wash.blue), alpha: 1))
            pane.identifier = NSUserInterfaceItemIdentifier(DesignRegion.listPane.identifier)
            let row = NSTableRowView(frame: NSRect(x: 8, y: 600, width: 244, height: 28))
            row.selectionHighlightStyle = .none
            row.isSelected = true
            row.addSubview(FixtureWindows.swatch(frame: row.bounds, colour: fill))
            pane.addSubview(row)
            content.addSubview(pane)
            outputs.append(try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "selection-\(index)", appearance: .dark)), into: run))
        }

        // Act
        let findings = outputs.map { ThemeDriftCheck.findings(in: $0.sidecar, pixels: $0.pixels) }

        // Assert
        #expect(outputs.allSatisfy { $0.sidecar.views.contains { $0.row == .selected } })
        #expect(findings[0].isEmpty, "\(findings[0])")
        let planted = findings[1].compactMap { finding -> [String]? in
            if case .themeDrift("selectedRow", _, let reasons) = finding.problem { reasons } else { nil }
        }
        #expect(planted.count == findings[1].count && !planted.isEmpty, "\(findings[1])")
        #expect(planted.allSatisfy { !$0.contains("hue") && !$0.isEmpty }, "\(planted)")
    }

    /// The critic pass keeps the window's z-order: a glass capsule under a view drawn after it (the search suggestions
    /// panel over the conversation header's star) stays under that view, which shows where the two cross, while a capsule
    /// nothing covers is still painted as glass. Before the fix every platter was painted over everything.
    @Test func criticPassKeepsAViewDrawnOverGlassOnTop() throws {
        // Arrange
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let covered = GlassFixtures.capsule(frame: NSRect(x: 100, y: 600, width: 60, height: 28), control: true)
        let open = GlassFixtures.capsule(frame: NSRect(x: 400, y: 600, width: 60, height: 28), control: true)
        let panel = FixtureWindows.swatch(frame: NSRect(x: 80, y: 560, width: 200, height: 100), colour: Self.nsColour(hex: 0x2B2D31))
        for view in [covered, open, panel] as [NSView] {
            content.addSubview(view)
        }
        let key = try RenderKey(surface: "fixture", state: "glass-under-panel", appearance: .light)

        // Act
        let output = try WindowRenderer.render(window, RenderRequest(key: key), into: run)
        let top = Int(content.bounds.height) - 614
        let underPanel = output.criticPixels.colour(x: 130 * 2, y: top * 2)
        let uncovered = output.criticPixels.colour(x: 430 * 2, y: top * 2)

        // Assert
        let panelColour = try #require(SRGBColour(hex: "#2B2D31"))
        #expect(underPanel.map { Self.near($0, panelColour) } == true, "\(String(describing: underPanel?.hex))")
        #expect(uncovered.map { Self.near($0, panelColour) } == false, "\(String(describing: uncovered?.hex))")
        let overCovered = GlassEmulation.overlays(above: covered, under: content, crossing: covered.convert(covered.bounds, to: nil))
        let overOpen = GlassEmulation.overlays(above: open, under: content, crossing: open.convert(open.bounds, to: nil))
        #expect(overCovered.count == 1 && overCovered.first === panel, "\(overCovered.map { "\(type(of: $0)) \($0.frame)" })")
        #expect(overOpen.isEmpty, "\(overOpen.map { "\(type(of: $0)) \($0.convert($0.visibleRect, to: nil))" }) over \(open.convert(open.bounds, to: nil))")
    }

    /// Whether `colour` is `target` within two 8-bit levels in each channel.
    static func near(_ colour: SRGBColour, _ target: SRGBColour) -> Bool {
        abs(colour.red - target.red) <= 2.0 / 255 && abs(colour.green - target.green) <= 2.0 / 255 && abs(colour.blue - target.blue) <= 2.0 / 255
    }

    /// An opaque sRGB colour from its hex value.
    static func nsColour(hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// `sidecar` as a render of the window not key.
    static func notKey(_ sidecar: RenderSidecar) -> RenderSidecar {
        RenderSidecar(
            render: sidecar.render, set: .i, scale: sidecar.scale, displayOptions: sidecar.displayOptions, transcriptTextSize: sidecar.transcriptTextSize,
            media: sidecar.media, views: sidecar.views, menus: sidecar.menus, initialKeyView: sidecar.initialKeyView, keyState: .notKey,
            scrollEdges: sidecar.scrollEdges, field: sidecar.field, toolbarTints: sidecar.toolbarTints)
    }

    /// `pixels` with `rect` (in points) painted `colour`.
    static func paint(_ colour: SRGBColour, in rect: DesignRect, over pixels: RenderPixels) -> RenderPixels {
        var bytes = pixels.bytes
        let scale = Double(pixels.scale)
        for y in Int(rect.y * scale)..<min(pixels.height, Int(rect.maxY * scale)) {
            for x in Int(rect.x * scale)..<min(pixels.width, Int(rect.maxX * scale)) {
                let index = (y * pixels.width + x) * 4
                bytes[index] = UInt8((colour.red * 255).rounded())
                bytes[index + 1] = UInt8((colour.green * 255).rounded())
                bytes[index + 2] = UInt8((colour.blue * 255).rounded())
                bytes[index + 3] = 255
            }
        }
        return RenderPixels(width: pixels.width, height: pixels.height, scale: pixels.scale, bytes: bytes) ?? pixels
    }
}
