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
                "band height", "toolbar item height", "search field width", "_NSThemeCloseWidget centre x", "rail width", "list pane join with the rail",
                "list row pitch", "right gutter", "bottom gutter", "header height", "message avatar side", "message avatar inset", "message text column",
            ], "\(planted)")
        #expect(planted.allSatisfy { $0.audit == .geometry })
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
        let wash = FabricColor.resolved(.listWashOpaque, in: dark)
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
        let views = [
            Self.view(0, nil, "NSThemeFrame", nil, DesignRect(x: 0, y: 0, width: 1440, height: 900)),
            Self.view(1, 0, "NSTitlebarContainerView", .toolbar, DesignRect(x: 0, y: 0, width: 1440, height: 40 + o)),
            Self.view(2, 1, "NSSearchField", nil, DesignRect(x: 557.5 + o / 2, y: 6, width: 325 - o, height: 28)),
            Self.view(3, 1, "NSToolbarItemViewer", nil, DesignRect(x: 100, y: 6, width: 28, height: 28 + o)),
            Self.view(4, 1, "_NSThemeCloseWidget", nil, DesignRect(x: 12 + o, y: 13, width: 14, height: 14)),
            Self.view(5, 1, "_NSThemeWidget", nil, DesignRect(x: 35, y: 13, width: 14, height: 14)),
            Self.view(6, 1, "_NSThemeZoomWidget", nil, DesignRect(x: 58, y: 13, width: 14, height: 14)),
            Self.view(7, 0, "NSView", .rail, DesignRect(x: 0, y: 40, width: 72 - o, height: 860)),
            Self.view(8, 0, "NSView", .listPane, DesignRect(x: 72, y: 40, width: 260, height: 860)),
            Self.view(9, 8, "NSTableRowView", nil, DesignRect(x: 80, y: 100, width: 244, height: 28 + o), row: .unselected),
            Self.view(10, 0, "NSView", .card, DesignRect(x: 340, y: 48, width: 1092 + o, height: 844 + o)),
            Self.view(11, 10, "NSView", .conversationHeader, DesignRect(x: 340, y: 48, width: 1092, height: 78 + o)),
            Self.view(12, 10, "NSView", .cardDocument, DesignRect(x: 340, y: 126, width: 1092, height: 700)),
            Self.view(13, 12, "NSTableRowView", .tableRow, DesignRect(x: 340, y: 200, width: 1092, height: 60), row: .unselected),
            Self.view(14, 13, "FabricUI.AvatarView", nil, DesignRect(x: 360 + o, y: 204, width: 36 - o, height: 36)),
            Self.view(
                15, 13, "FabricUI.MessageTextView", nil, DesignRect(x: 408 + o, y: 204, width: 600, height: 18),
                text: SidecarTextRun(
                    text: "Pushed the padding fix.", font: ".AppleSystemUIFont", size: 14, weight: 0, ink: .context, colourRole: nil,
                    frame: DesignRect(x: 408 + o, y: 204, width: 160, height: 18))),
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
