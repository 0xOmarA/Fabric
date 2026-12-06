import AppKit
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The audits of DESIGN.md 5.5 that revision 3 adds or rewrites, each planting the mistakes it exists to catch beside
/// the correct form (5.1 "Proven"): the geometry check over FabricMetric's values, `ColourAudit`'s placement rules over
/// FabricUI's palette, and the accessibility audit the renderer runs over the live window.
@MainActor
@Suite(.scratchDirectory)
struct RevisionThreeAuditTests {
    /// A window laid out on FabricMetric's values passes the geometry check; the same window with each part two points
    /// off (the band, a toolbar item, the search field, the close button, the rail, the list's join, a list row, the
    /// right and bottom gutters, the header, the message avatar and the text column) is flagged once per part.
    @Test func geometryAuditFlagsFramesOffTheirTokens() throws {
        // Arrange
        let key = try RenderKey(surface: "fixture", state: "geometry", appearance: .light)
        let right = GeometryFixture(offset: 0).sidecar(key: key)
        let wrong = GeometryFixture(offset: 2).sidecar(key: key)
        let spec = GeometrySpecs.fabric(for: right)

        // Act
        let clean = GeometryAudit.findings(in: right, spec: spec)
        let planted = GeometryAudit.findings(in: wrong, spec: spec)

        // Assert
        #expect(clean.isEmpty, "\(clean)")
        let elements = planted.compactMap { finding -> String? in
            if case .geometry(let element, _, _) = finding.problem { element } else { nil }
        }
        #expect(
            Set(elements) == [
                "band height", "toolbar item height", "search field leading", "_NSThemeCloseWidget centre x", "rail width", "list pane join with the rail",
                "list row pitch", "right gutter", "bottom gutter", "header height", "message avatar side", "message avatar inset", "message text column",
            ], "\(planted)")
        #expect(planted.allSatisfy { $0.audit == .geometry })
    }

    /// The named parts of 5.5's geometry list on FabricMetric's values pass; the same window with each part two points
    /// off (or past its range) is flagged once per measurement: the rail's tiles, radius and pitches, the list pane's
    /// width, header, selection inset and radius and section labels, card corners, header hairlines, the readable
    /// measure, the hover bar, its cells, rise and inset, reaction pills and gaps, the replies bar, the date divider and
    /// New line bands, the composer's height, insets and Send, the typing strip, and the right and results cards.
    @Test func geometryAuditFlagsNamedPartsOffTheirTokens() throws {
        // Arrange
        let key = try RenderKey(surface: "fixture", state: "geometry-parts", appearance: .light)
        let right = GeometryPartsFixture(offset: 0).sidecar(key: key)
        let wrong = GeometryPartsFixture(offset: 2).sidecar(key: key)
        let spec = GeometrySpecs.fabric(for: right)

        // Act
        let clean = GeometryAudit.findings(in: right, spec: spec)
        let planted = GeometryAudit.findings(in: wrong, spec: spec)

        // Assert
        #expect(clean.isEmpty, "\(clean)")
        let elements = planted.compactMap { finding -> String? in
            if case .geometry(let element, _, _) = finding.problem { element } else { nil }
        }
        #expect(Set(elements) == GeometryPartsFixture.elements, "\(Set(elements).symmetricDifference(GeometryPartsFixture.elements))")
    }

    /// Below the narrow width the cards lose their gutters: a card 8 pt from the edges of a 979 pt window is flagged,
    /// one that reaches them is not.
    @Test func geometryAuditTakesTheGuttersAwayBelowTheNarrowWidth() throws {
        // Arrange
        let key = try RenderKey(surface: "fixture", state: "narrow", appearance: .dark, size: DesignSize(width: 979, height: 720))
        let floating = GeometryFixture.cardOnly(key: key, gutter: 8)
        let edgeToEdge = GeometryFixture.cardOnly(key: key, gutter: 0)
        let spec = GeometrySpecs.fabric(for: floating)

        // Act
        let floatingFindings = GeometryAudit.findings(in: floating, spec: spec)
        let edgeFindings = GeometryAudit.findings(in: edgeToEdge, spec: spec)

        // Assert
        #expect(edgeFindings.isEmpty, "\(edgeFindings)")
        #expect(
            floatingFindings.map(\.problem) == [
                .geometry(element: "right gutter", measured: 8, expected: 0), .geometry(element: "bottom gutter", measured: 8, expected: 0),
            ], "\(floatingFindings)")
    }

    /// `ColourAudit` with revision 3's rules over FabricUI's palette: in a dark card the card's fill, its text and the New
    /// line beside its label pass; a list-pane theme fill inside the card, `newLine` with no "New" label beside it, a
    /// `favouriteStar` mark inside glass beside the label colours glass allows, a colour no role resolves to, and red on
    /// a plain view are each flagged; and the same theme fill in the list pane (the frame) and red on a failed send's
    /// line pass.
    @Test func colourAuditFlagsColoursWithoutARoleAndRedOutsideFailure() throws {
        // Arrange
        let key = try RenderKey(surface: "fixture", state: "colours", appearance: .dark)
        let dark = FabricUI.DesignAppearance.dark
        let palette = ColourPalettes.fabric
        let card = FabricColor.resolved(.cardBackground, in: dark)
        let body = FabricColor.resolved(.bodyText, in: dark)
        let newLine = FabricColor.resolved(.newLine, in: dark)
        let wash = FabricColor.resolved(.listWashOpaque, in: dark, theme: .aubergine)
        let star = FabricColor.resolved(.favouriteStar, in: dark)
        let glassLabel = FabricColor.resolved(.glassLabel, in: dark)
        let red = FabricColor.resolved(.failure, in: dark)
        let views = ColourFixture.views(
            card: ColourPalettes.srgb(card), body: ColourPalettes.srgb(body), newLine: ColourPalettes.srgb(newLine), wash: ColourPalettes.srgb(wash),
            star: ColourPalettes.srgb(star), glassLabel: ColourPalettes.srgb(glassLabel), red: ColourPalettes.srgb(red),
            stray: try #require(SRGBColour(hex: "#13579B")))
        let sidecar = RenderSidecar(render: key, set: .a, scale: 2, displayOptions: .standard, transcriptTextSize: 14, media: .ready, views: views, menus: [])

        // Act
        let findings = ColourAudit.findings(in: sidecar, palette: palette)

        // Assert
        let byView = Dictionary(grouping: findings, by: { $0.view ?? -1 }).mapValues { $0.map(\.problem) }
        #expect(byView[ColourFixture.card] == nil, "\(findings)")
        #expect(byView[ColourFixture.body] == nil, "\(findings)")
        #expect(byView[ColourFixture.newLine] == nil, "\(findings)")
        #expect(byView[ColourFixture.paneFill] == nil, "\(findings)")
        #expect(byView[ColourFixture.glassText] == nil, "\(findings)")
        #expect(byView[ColourFixture.themeInCard] == [.themeRoleInCard(role: "listWashOpaque", className: "NSView")], "\(findings)")
        #expect(byView[ColourFixture.strayNewLine] == [.newLineOutsideTheNewLine(className: "NSView")], "\(findings)")
        #expect(byView[ColourFixture.glassMark] == [.colourOnGlass(role: "favouriteStar", className: "NSView")], "\(findings)")
        #expect(byView[ColourFixture.stray]?.contains { if case .colourWithoutRole = $0 { true } else { false } } == true, "\(findings)")
        #expect(byView[ColourFixture.plainRed] == [.redOutsideFailure(className: "NSView")], "\(findings)")
        #expect(byView[ColourFixture.failureLine] == nil, "\(findings)")
    }

    /// `ColourAudit` with the production palette over a real dark render of a glass capsule in the bottom accessory:
    /// AppKit's own label colour (a label in `labelColor`, recorded by its catalog name) and the template bell glyph of
    /// the capsule's button pass, as 2.9.7 rule 7 allows label roles on glass, while a `favouriteStar` label in the same
    /// capsule is flagged. A palette that named the [Sys] roles only by FabricUI's names matched `labelColor` to the
    /// first role with its value (`cardRim`) and flagged both.
    @Test func colourAuditPassesAppKitLabelsOnGlassAndFlagsAColouredMark() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let accessory = GlassFixtures.region(.bottomAccessory, frame: NSRect(x: 400, y: 20, width: 600, height: 60))
        let capsule = GlassFixtures.capsule(frame: NSRect(x: 10, y: 8, width: 560, height: 44), control: true)
        let glassContent = try #require(capsule.contentView)
        glassContent.addSubview(FixtureWindows.label("Message Alice", frame: NSRect(x: 48, y: 13, width: 200, height: 18), colour: .labelColor))
        glassContent.addSubview(FixtureWindows.label("Starred", frame: NSRect(x: 300, y: 13, width: 120, height: 18), colour: FabricColor.color(.favouriteStar)))
        accessory.addSubview(capsule)
        content.addSubview(accessory)
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let output = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "glass-labels", appearance: .dark)), into: run)

        // Act
        let findings = ColourAudit.findings(in: output.sidecar, palette: ColourPalettes.fabric)

        // Assert
        let label = try #require(output.sidecar.views.first { $0.textRuns.contains { $0.text == "Message Alice" } })
        let starred = try #require(output.sidecar.views.first { $0.textRuns.contains { $0.text == "Starred" } })
        let bell = try #require(output.sidecar.views.first { $0.symbols.contains { $0.name == "bell" } })
        let onGlass = Dictionary(grouping: findings.filter { if case .colourOnGlass = $0.problem { true } else { false } }, by: { $0.view ?? -1 })
        #expect(label.textRuns.first?.colourRole == "labelColor")
        #expect(onGlass[label.id] == nil, "\(findings)")
        #expect(onGlass[bell.id] == nil, "\(findings)")
        #expect(onGlass[starred.id]?.map(\.problem) == [.colourOnGlass(role: "favouriteStar", className: "NSTextField")], "\(findings)")
    }

    /// Principle 13's frame and 3.24's Settings rule over FabricUI's palette: the list pane's theme wash in the rail
    /// passes, and so does the same wash inside a Settings Appearance example; the wash in a sheet and in a view no
    /// region holds (a popover's content) is flagged as outside the frame, and in the Settings window outside its
    /// examples as `settingsCarriesNoThemeColourOutsideExamples`.
    @Test func colourAuditKeepsThemeRolesInTheFrameAndOutOfSettings() throws {
        // Arrange
        let wash = ColourPalettes.srgb(FabricColor.resolved(.listWashOpaque, in: .light, theme: .aubergine))
        let frame = DesignRect(x: 0, y: 0, width: 100, height: 100)
        let views = [
            ColourFixture.view(0, parent: nil, region: nil, frame: DesignRect(x: 0, y: 0, width: 1440, height: 900)),
            ColourFixture.view(1, parent: 0, region: .rail, frame: frame),
            ColourFixture.view(2, parent: 1, region: nil, frame: frame, fill: wash, role: "listWashOpaque"),
            ColourFixture.view(3, parent: 0, region: .sheetContent, frame: frame),
            ColourFixture.view(4, parent: 3, region: nil, frame: frame, fill: wash, role: "listWashOpaque"),
            ColourFixture.view(5, parent: 0, region: nil, frame: frame, fill: wash, role: "listWashOpaque"),
            ColourFixture.view(6, parent: 0, region: .settingsWindow, frame: frame),
            ColourFixture.view(7, parent: 6, region: nil, frame: frame, fill: wash, role: "listWashOpaque"),
            ColourFixture.view(8, parent: 6, region: .settingsExample, frame: frame),
            ColourFixture.view(9, parent: 8, region: nil, frame: frame, fill: wash, role: "listWashOpaque"),
        ]
        let sidecar = RenderSidecar(
            render: try RenderKey(surface: "fixture", state: "theme-places", appearance: .light), set: .a, scale: 2, displayOptions: .standard,
            transcriptTextSize: 14, media: .ready, views: views, menus: [])

        // Act
        let findings = ColourAudit.findings(in: sidecar, palette: ColourPalettes.fabric)

        // Assert
        let byView = Dictionary(grouping: findings, by: { $0.view ?? -1 }).mapValues { $0.map(\.problem) }
        #expect(byView[2] == nil, "\(findings)")
        #expect(byView[4] == [.themeRoleOutsideTheFrame(role: "listWashOpaque", className: "NSView")], "\(findings)")
        #expect(byView[5] == [.themeRoleOutsideTheFrame(role: "listWashOpaque", className: "NSView")], "\(findings)")
        #expect(byView[7] == [.themeColourInSettings(role: "listWashOpaque", className: "NSView")], "\(findings)")
        #expect(byView[9] == nil, "\(findings)")
    }

    /// `fontsAreLatoOrMonaco` over a real render (principle 19): labels drawn through FabricFont's roles (Lato regular,
    /// Lato black, Lato italic, Lato's tabular digits, Roboto Mono for code), Apple Color Emoji and an emoji-only label in the
    /// system font pass, as AppKit records them; a label left in the system font (a role that fell back to SF Pro), a
    /// Helvetica label and a Menlo label in the same window are each flagged once.
    @Test func fontAuditFlagsRunsOutsideLatoAndMonaco() throws {
        // Arrange
        let window = FixtureWindows.make()
        let content = try #require(window.contentView)
        let fonts: [(String, NSFont)] = [
            ("Body", FabricFont.font(.messageBody)), ("Name", FabricFont.font(.senderName)), ("Emote", FabricFont.font(.messageEmote)),
            ("Count", FabricFont.font(.listCount)), ("Code", FabricFont.font(.inlineCode)), ("Emoji", FabricFont.emoji(size: 15)),
            ("\u{1F44D}", NSFont.systemFont(ofSize: 15)), ("System", NSFont.systemFont(ofSize: 15)),
            ("Helvetica", try #require(NSFont(name: "Helvetica", size: 15))), ("Menlo", try #require(NSFont(name: "Menlo-Regular", size: 15))),
        ]
        for (index, entry) in fonts.enumerated() {
            let label = FixtureWindows.label(entry.0, frame: NSRect(x: 40, y: 20 + index * 26, width: 200, height: 20), colour: .labelColor)
            label.font = entry.1
            content.addSubview(label)
        }
        let run = RenderRunFolder(url: try TestScratch.newFolder(named: "renders"))
        let output = try WindowRenderer.render(window, RenderRequest(key: try RenderKey(surface: "fixture", state: "fonts", appearance: .light)), into: run)

        // Act
        let findings = FontAudit.findings(in: output.sidecar)

        // Assert
        let flagged = findings.compactMap { finding -> String? in
            if case .fontNotFabric(_, let text) = finding.problem { text } else { nil }
        }
        #expect(flagged.sorted() == ["Helvetica", "Menlo", "System"], "\(findings)")
        #expect(findings.allSatisfy { $0.audit == .font })
    }

    /// In dark, a card's fill that resolves to a role whose dark value is not neutral is flagged
    /// (`noticeSurfacesAreNeutralInDark`), while the same role in light is not judged by the dark rule.
    @Test func colourAuditKeepsDarkCardFillsNeutral() throws {
        // Arrange
        let plum = try #require(SRGBColour(hex: "#3A1342"))
        let palette = ColourRolePalette(
            roles: [
                FabricTestHarness.ColourRole(
                    name: "plumSurface",
                    values: [AppearanceVariant(appearance: .dark, contrast: .standard): [plum], AppearanceVariant(appearance: .light, contrast: .standard): [plum]],
                    traits: []),
            ], redAllowedRoles: [])
        let views = [ColourFixture.view(0, parent: nil, region: .card, frame: DesignRect(x: 0, y: 0, width: 400, height: 300), fill: plum)]
        let renders = try [FabricTestHarness.DesignAppearance.dark, .light].map { appearance in
            RenderSidecar(
                render: try RenderKey(surface: "fixture", state: "neutral", appearance: appearance), set: .a, scale: 2, displayOptions: .standard,
                transcriptTextSize: 14, media: .ready, views: views, menus: [])
        }

        // Act
        let findings = renders.map { ColourAudit.findings(in: $0, palette: palette).map(\.problem) }

        // Assert
        #expect(findings == [[.notNeutralInDark(role: "plumSurface", className: "NSView")], []], "\(findings)")
    }

    /// The accessibility audit over a live window: a symbol-only button with a label and a tooltip and the field as
    /// drawn pass; an image-only button with no description is flagged for its label and its tooltip, and a field
    /// exposed to accessibility is flagged. The window's traffic lights, which the system labels on screen, are not
    /// Fabric's to judge.
    @Test func accessibilityAuditFlagsUnlabelledControlsMissingTooltipsAndAnExposedField() throws {
        // Arrange
        let good = FixtureWindows.make()
        let bad = FixtureWindows.make()
        for (window, labelled) in [(good, true), (bad, false)] {
            let content = try #require(window.contentView)
            let field = FieldView(state: FieldState(options: .fixed(.standard)), frame: content.bounds)
            field.setAccessibilityElement(!labelled)
            content.addSubview(field)
            let image = labelled ? NSImage(systemSymbolName: "bell", accessibilityDescription: "Notifications") : NSImage(size: NSSize(width: 16, height: 16))
            let button = NSButton(image: image ?? NSImage(), target: nil, action: nil)
            button.frame = NSRect(x: 40, y: 40, width: 28, height: 28)
            button.imagePosition = .imageOnly
            if labelled {
                button.toolTip = "Notifications"
            }
            content.addSubview(button)
        }
        let key = try RenderKey(surface: "fixture", state: "accessibility", appearance: .light)

        // Act
        let clean = RenderAccessibility.findings(of: good, render: key)
        let planted = RenderAccessibility.findings(of: bad, render: key).map(\.problem.description)

        // Assert
        #expect(clean.isEmpty, "\(clean)")
        #expect(planted.contains { $0.hasPrefix("AXButton has no label") }, "\(planted)")
        #expect(planted.contains { $0.hasPrefix("symbol-only AXButton") && $0.hasSuffix("has no tooltip") }, "\(planted)")
        #expect(planted.contains { $0.hasPrefix("the field FabricUI.FieldView is exposed") }, "\(planted)")
    }
}

/// A sidecar of the shell's fixed parts laid out on FabricMetric's values, every value moved by `offset` points.
struct GeometryFixture {
    /// The points every part is moved by.
    let offset: Double

    /// The sidecar of a 1440 x 900 window.
    func sidecar(key: RenderKey) -> RenderSidecar {
        let o = offset
        let rail = Double(FabricMetric[.railWidth])
        let list = 260.0
        let card = rail + list
        let cardWidth = 1440 - card - 4
        let views = [
            Self.view(0, nil, "NSThemeFrame", nil, DesignRect(x: 0, y: 0, width: 1440, height: 900)),
            Self.view(1, 0, "NSTitlebarContainerView", .toolbar, DesignRect(x: 0, y: 0, width: 1440, height: 40 + o)),
            Self.view(2, 1, "NSSearchField", nil, DesignRect(x: card + o, y: 6, width: 665, height: 28)),
            Self.view(3, 1, "NSToolbarItemViewer", nil, DesignRect(x: 100, y: 6, width: 28, height: 28 + o)),
            Self.view(4, 1, "_NSThemeCloseWidget", nil, DesignRect(x: 12 + o, y: 13, width: 14, height: 14)),
            Self.view(5, 1, "_NSThemeWidget", nil, DesignRect(x: 35, y: 13, width: 14, height: 14)),
            Self.view(6, 1, "_NSThemeZoomWidget", nil, DesignRect(x: 58, y: 13, width: 14, height: 14)),
            Self.view(7, 0, "NSView", .rail, DesignRect(x: 0, y: 40, width: rail - o, height: 860)),
            Self.view(8, 0, "NSView", .listPane, DesignRect(x: rail, y: 40, width: list, height: 860)),
            Self.view(9, 8, "NSTableRowView", nil, DesignRect(x: rail + 8, y: 100, width: list - 16, height: 28 + o), row: .unselected),
            Self.view(10, 0, "NSView", .card, DesignRect(x: card, y: 40, width: cardWidth + o, height: 856 + o)),
            Self.view(11, 10, "NSView", .conversationHeader, DesignRect(x: card, y: 40, width: cardWidth, height: 87 + o)),
            Self.view(12, 10, "NSView", .cardDocument, DesignRect(x: card, y: 127, width: cardWidth, height: 700)),
            Self.view(13, 12, "NSTableRowView", .tableRow, DesignRect(x: card, y: 200, width: cardWidth, height: 60), row: .unselected),
            Self.view(14, 13, "FabricUI.AvatarView", nil, DesignRect(x: card + 20 + o, y: 204, width: 36 - o, height: 36)),
            Self.view(
                15, 13, "FabricUI.MessageTextView", nil, DesignRect(x: card + 64 + o, y: 204, width: 600, height: 18),
                text: SidecarTextRun(
                    text: "Pushed the padding fix.", font: ".AppleSystemUIFont", size: 14, weight: 0, ink: .context, colourRole: nil,
                    frame: DesignRect(x: card + 64 + o, y: 204, width: 160, height: 18))),
        ]
        return RenderSidecar(render: key, set: .a, scale: 2, displayOptions: .standard, transcriptTextSize: 14, media: .ready, views: views, menus: [])
    }

    /// A window of `key`'s size holding one card `gutter` points from its right and bottom edges.
    static func cardOnly(key: RenderKey, gutter: Double) -> RenderSidecar {
        let width = Double(key.size.width)
        let height = Double(key.size.height)
        let views = [
            view(0, nil, "NSThemeFrame", nil, DesignRect(x: 0, y: 0, width: width, height: height)),
            view(1, 0, "NSView", .card, DesignRect(x: 300, y: 40, width: width - 300 - gutter, height: height - 40 - gutter)),
        ]
        return RenderSidecar(render: key, set: .b, scale: 2, displayOptions: .standard, transcriptTextSize: 14, media: .ready, views: views, menus: [])
    }

    /// One view record.
    static func view(
        _ id: Int, _ parent: Int?, _ className: String, _ region: DesignRegion?, _ frame: DesignRect, row: RowSelection = .notARow, text: SidecarTextRun? = nil
    ) -> SidecarView {
        SidecarView(
            id: id, parent: parent, className: className, origin: .system(framework: "AppKit"), identifier: nil, region: region, frame: frame,
            visibility: .shown, alpha: 1, glass: .notGlass, colours: [], textRuns: text.map { [$0] } ?? [], symbols: [], accessibility: nil,
            nextKeyView: nil, bubble: nil, row: row)
    }
}

/// The views of `ColourAudit`'s revision 3 test: a dark card with its text, the New line and its label, a stray
/// `newLine`, a theme fill inside the card, the list pane's own theme fill, a glass capsule with label text and a star
/// mark, a colour no role has, red on a plain view and on a failed send's line. Fills that name their role record it,
/// as FabricColor's named colours do, so each matches its own role where two roles share a value.
enum ColourFixture {
    /// The card.
    static let card = 1
    /// The card's body text.
    static let body = 2
    /// The New line's rule.
    static let newLine = 4
    /// `newLine` on a view with no "New" label beside it.
    static let strayNewLine = 6
    /// A theme fill inside the card.
    static let themeInCard = 7
    /// The list pane's theme fill.
    static let paneFill = 8
    /// Label text on glass.
    static let glassText = 10
    /// A star mark on glass.
    static let glassMark = 11
    /// A colour no role resolves to.
    static let stray = 12
    /// Red on a plain view.
    static let plainRed = 13
    /// Red on a failed send's line, recorded as `failure`.
    static let failureLine = 14

    /// The views, with the colours resolved from FabricUI for dark.
    static func views(
        card cardFill: SRGBColour, body bodyInk: SRGBColour, newLine newLineInk: SRGBColour, wash: SRGBColour, star: SRGBColour,
        glassLabel: SRGBColour, red: SRGBColour, stray strayColour: SRGBColour
    ) -> [SidecarView] {
        let label = SidecarTextRun(
            text: ColourAudit.newLineLabel, font: ".AppleSystemUIFont", size: 12, weight: 0.3, ink: .declared(newLineInk), colourRole: "newLine",
            frame: DesignRect(x: 1300, y: 400, width: 30, height: 14))
        let bodyRun = SidecarTextRun(
            text: "Pushed the padding fix.", font: ".AppleSystemUIFont", size: 14, weight: 0, ink: .declared(bodyInk), colourRole: "bodyText",
            frame: DesignRect(x: 408, y: 300, width: 160, height: 18))
        let glassRun = SidecarTextRun(
            text: "Message Design Review", font: ".AppleSystemUIFont", size: 14, weight: 0, ink: .declared(glassLabel), colourRole: "glassLabel",
            frame: DesignRect(x: 420, y: 820, width: 200, height: 18))
        return [
            view(0, parent: nil, region: nil, frame: DesignRect(x: 0, y: 0, width: 1440, height: 900)),
            view(card, parent: 0, region: .card, frame: DesignRect(x: 340, y: 48, width: 1092, height: 844), fill: cardFill, role: "cardBackground"),
            view(body, parent: card, region: nil, frame: DesignRect(x: 408, y: 300, width: 600, height: 18), text: bodyRun),
            view(3, parent: card, region: nil, frame: DesignRect(x: 340, y: 400, width: 1092, height: 16)),
            view(newLine, parent: 3, region: nil, frame: DesignRect(x: 360, y: 407, width: 920, height: 1), fill: newLineInk, role: "newLine"),
            view(5, parent: 3, region: nil, frame: DesignRect(x: 1300, y: 400, width: 30, height: 14), text: label),
            view(strayNewLine, parent: card, region: nil, frame: DesignRect(x: 360, y: 500, width: 920, height: 1), fill: newLineInk, role: "newLine"),
            view(themeInCard, parent: card, region: nil, frame: DesignRect(x: 360, y: 600, width: 400, height: 30), fill: wash, role: "listWashOpaque"),
            view(paneFill, parent: 0, region: .listPane, frame: DesignRect(x: 72, y: 40, width: 260, height: 860), fill: wash, role: "listWashOpaque"),
            view(9, parent: card, region: .bottomAccessory, frame: DesignRect(x: 400, y: 800, width: 900, height: 60), glass: .effectView(style: "regular")),
            view(glassText, parent: 9, region: nil, frame: DesignRect(x: 420, y: 820, width: 200, height: 18), text: glassRun),
            view(glassMark, parent: 9, region: nil, frame: DesignRect(x: 1250, y: 815, width: 30, height: 30), fill: star, role: "favouriteStar"),
            view(stray, parent: 0, region: nil, frame: DesignRect(x: 20, y: 20, width: 20, height: 20), fill: strayColour),
            view(plainRed, parent: 0, region: nil, frame: DesignRect(x: 50, y: 20, width: 20, height: 20), fill: red),
            view(failureLine, parent: 0, region: nil, frame: DesignRect(x: 80, y: 20, width: 20, height: 2), fill: red, role: "failure"),
        ]
    }

    /// One view record.
    static func view(
        _ id: Int, parent: Int?, region: DesignRegion?, frame: DesignRect, fill: SRGBColour? = nil, role: String? = nil, text: SidecarTextRun? = nil,
        glass: GlassKind = .notGlass
    ) -> SidecarView {
        SidecarView(
            id: id, parent: parent, className: "NSView", origin: .system(framework: "AppKit"), identifier: nil, region: region, frame: frame,
            visibility: .shown, alpha: 1, glass: glass, colours: fill.map { [SidecarColour(slot: .background, colour: $0, role: role, source: .colour)] } ?? [],
            textRuns: text.map { [$0] } ?? [], symbols: [], accessibility: nil, nextKeyView: nil, bubble: nil)
    }
}

/// A 1440 x 900 window holding one of each named part of 5.5's geometry list, on FabricMetric's values or `offset`
/// points off them (a range's widest value plus `offset`), each part moved on its own so each measurement can fail
/// alone.
struct GeometryPartsFixture {
    /// The points every part is moved by.
    let offset: Double

    /// Every measurement the planted window gets wrong.
    static let elements: Set<String> = [
        "rail tile side", "rail tile radius", "rail tab pitch", "rail space pitch", "list pane width", "list header height", "selection leading inset",
        "selection trailing inset", "selection radius", "section label leading edge", "card corner radius", "header hairline at the header's bottom",
        "side-by-side header hairlines at one y", "right card width", "results card width", "text frame beyond the readable measure",
        "hover bar height", "hover bar rise", "hover bar trailing inset", "hover bar cell", "reaction pill height", "reaction gap",
        "replies bar height", "date divider band", "New line band", "composer height", "composer leading inset", "composer trailing inset",
        "composer bottom inset", "composer Send", "typing strip height",
    ]

    /// The sidecar of the window.
    func sidecar(key: RenderKey) -> RenderSidecar {
        let o = offset
        let p = GeometrySpecs.parts(listSize: .medium)
        let rail = Double(FabricMetric[.railWidth])
        let header = Double(FabricMetric[.headerHeight])
        let listWidth = p.listWidth.upperBound + o
        let card = DesignRect(x: 400, y: 48, width: 1440 - 4 - 400, height: 900 - 4 - 48)
        let barY = 400 - p.hoverBarRise + o
        let composerHeight = p.composerRows[0] + o
        let views = [
            Self.view(0, nil, nil, nil, DesignRect(x: 0, y: 0, width: 1440, height: 900)),
            Self.view(1, 0, .rail, nil, DesignRect(x: 0, y: 40, width: rail, height: 860)),
            Self.view(2, 1, nil, .railTile, DesignRect(x: 18, y: 50, width: p.railTile + o, height: p.railTile), radius: p.railTileRadius + o),
            Self.view(3, 1, nil, .railTab, DesignRect(x: 18, y: 102, width: p.railTile, height: p.railTile)),
            Self.view(4, 1, nil, .railTab, DesignRect(x: 18, y: 102 + p.railTabPitch + o, width: p.railTile, height: p.railTile)),
            Self.view(5, 1, nil, .railSpace, DesignRect(x: 20, y: 298, width: p.railSpaceTile, height: p.railSpaceTile)),
            Self.view(6, 1, nil, .railSpace, DesignRect(x: 20, y: 298 + p.railSpacePitch + o, width: p.railSpaceTile, height: p.railSpaceTile)),
            Self.view(7, 0, .listPane, nil, DesignRect(x: rail, y: 40, width: listWidth, height: 860)),
            Self.view(8, 7, nil, .listHeader, DesignRect(x: rail, y: 40, width: listWidth, height: p.listHeader + o)),
            Self.view(
                9, 7, nil, .listSelection,
                DesignRect(x: rail + p.paneRim + p.selectionInset + o, y: 120, width: listWidth - 2 * p.paneRim - 2 * p.selectionInset, height: 28),
                radius: p.selectionRadius + o),
            Self.view(
                10, 7, nil, .listSectionLabel, DesignRect(x: rail + p.paneRim + p.sectionLabel + o, y: 160, width: 100, height: 16),
                text: DesignRect(x: rail + p.paneRim + p.sectionLabel + o, y: 160, width: 60, height: 16)),
            Self.view(11, 0, .card, nil, card, radius: p.cardRadius + o),
            Self.view(12, 11, .conversationHeader, nil, DesignRect(x: card.x, y: 48, width: card.width, height: header)),
            Self.view(13, 12, nil, .headerHairline, DesignRect(x: card.x, y: 48 + header - 1 - o, width: card.width, height: 1)),
            Self.view(14, 0, nil, .rightCard, DesignRect(x: 900, y: 48, width: p.rightCardMinimum - o, height: 400)),
            Self.view(15, 14, .conversationHeader, nil, DesignRect(x: 900, y: 48, width: 300, height: header)),
            Self.view(16, 15, nil, .headerHairline, DesignRect(x: 900, y: 48 + header - 1, width: 300, height: 1)),
            Self.view(17, 0, nil, .searchResults, DesignRect(x: 900, y: 500, width: p.searchResultsWidth.upperBound + o, height: 300)),
            Self.view(18, 11, nil, .messageText, DesignRect(x: 464, y: 300, width: p.readableMeasure + o, height: 18)),
            Self.view(19, 11, .tableRow, nil, DesignRect(x: card.x, y: 400, width: card.width, height: 40)),
            Self.view(
                20, 11, nil, .hoverBar, DesignRect(x: card.maxX - p.hoverBarInset - o - 200, y: barY, width: 200, height: p.hoverBar + o)),
            Self.view(21, 20, nil, .hoverCell, DesignRect(x: card.maxX - 200, y: barY + 2.5, width: p.hoverCell, height: p.hoverCell + o)),
            Self.view(22, 11, nil, .reactionPill, DesignRect(x: 464, y: 460, width: 40, height: p.reactionPill + o)),
            Self.view(23, 11, nil, .reactionPill, DesignRect(x: 504 + p.reactionGap + o, y: 460, width: 40, height: p.reactionPill + o)),
            Self.view(24, 11, nil, .repliesBar, DesignRect(x: 464, y: 500, width: 300, height: p.repliesBar + o)),
            Self.view(25, 11, nil, .dateDivider, DesignRect(x: card.x, y: 540, width: card.width, height: p.dateDivider + o)),
            Self.view(26, 11, nil, .newLine, DesignRect(x: 464, y: 580, width: 600, height: p.newLine + o)),
            Self.view(
                27, 11, nil, .composer,
                DesignRect(
                    x: card.x + p.composerSideInset + o, y: card.maxY - p.composerBottom - o - composerHeight, width: card.width - 2 * p.composerSideInset,
                    height: composerHeight)),
            Self.view(28, 27, nil, .composerSend, DesignRect(x: 1300, y: 800, width: p.composerSend + o, height: p.composerSend)),
            Self.view(29, 11, nil, .typingStrip, DesignRect(x: 464, y: 760, width: 300, height: p.typingStrip + o)),
        ]
        return RenderSidecar(render: key, set: .a, scale: 2, displayOptions: .standard, transcriptTextSize: 14, media: .ready, views: views, menus: [])
    }

    /// One view record naming `region` and `part` through its identifier, with a corner radius and a text run where
    /// given.
    static func view(
        _ id: Int, _ parent: Int?, _ region: DesignRegion?, _ part: GeometryPart?, _ frame: DesignRect, radius: Double? = nil, text: DesignRect? = nil
    ) -> SidecarView {
        let words = [region?.identifier, part?.identifier].compactMap(\.self)
        return SidecarView(
            id: id, parent: parent, className: "NSView", origin: .system(framework: "AppKit"), identifier: words.isEmpty ? nil : words.joined(separator: " "),
            region: region, frame: frame, visibility: .shown, alpha: 1, glass: .notGlass, colours: [],
            textRuns: text.map { [SidecarTextRun(text: "Channels", font: ".AppleSystemUIFont", size: 13, weight: 0.3, ink: .context, colourRole: nil, frame: $0)] } ?? [],
            symbols: [], accessibility: nil, nextKeyView: nil, bubble: nil,
            layer: SidecarLayerFacts(effects: [], vibrancy: .refused, material: .none, cornerRadius: radius))
    }
}
