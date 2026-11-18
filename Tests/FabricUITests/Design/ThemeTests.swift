import AppKit
import FabricPresentation
import FabricUI
import Foundation
import Testing

/// The theme as data and its colour rules (DESIGN.md 2.6, 2.7): the record and its fixture, four values per role, the
/// drift limits, the neutral dark card, Slack's dark marks, the call roles, the contrast pairs, and the built-in theme
/// as the default.
@Suite
struct ThemeTests {
    /// `FabricTheme.aubergine` decodes from and encodes to `Theme-aubergine.json`: the fixture decodes to the constant,
    /// and the constant encodes to the fixture's JSON object.
    @Test func themeRecordMatchesItsFixture() throws {
        // Arrange
        let data = try Data(contentsOf: ThemeFixture.url)

        // Act
        let decoded = try JSONDecoder().decode(FabricTheme.self, from: data)
        let encoded = try JSONEncoder().encode(FabricTheme.aubergine)

        // Assert
        #expect(decoded == FabricTheme.aubergine)
        let fixture = try JSONSerialization.jsonObject(with: data) as? NSDictionary
        let constant = try JSONSerialization.jsonObject(with: encoded) as? NSDictionary
        #expect(fixture != nil && fixture == constant)
    }

    /// Every [T] role `FabricColor` resolves reads the theme it is given: with a test theme whose every colour is a
    /// distinct test colour, each [T] role returns that theme's value in all four appearances, and no card role changes.
    @Test func themeRolesComeFromTheRecord() {
        // Arrange
        let test = TestTheme.distinct()
        let cards = ColourRole.allCases.map { role in DesignAppearance.allCases.map { FabricColor.resolved(role, in: $0) } }

        // Act
        let fromTest = ThemeColourRole.allCases.map { role in DesignAppearance.allCases.map { FabricColor.resolved(role, in: $0, theme: test) } }
        let expected = ThemeColourRole.allCases.map { role in test.colours[role].all.map { $0?.value ?? FabricColor.clear } }
        let cardsAfter = ColourRole.allCases.map { role in DesignAppearance.allCases.map { FabricColor.resolved(role, in: $0) } }

        // Assert
        #expect(fromTest == expected)
        #expect(Set(fromTest.flatMap { $0 }.filter { $0.alpha > 0 }.map(\.hex)).count > ThemeColourRole.allCases.count)
        #expect(cardsAfter == cards)
    }

    /// Every custom role has a value or an explicit "none" in all four appearances, and every [Sys] role is the AppKit
    /// colour itself in each (`accent` through `controlAccentColor`, `focusRing` through `accent`).
    @Test func customRolesHaveFourValues() {
        // Arrange
        let system: Set<ColourRole> = [.glassLabel, .glassSecondary, .placeholder, .disabledGlyph, .glassFill, .accent, .focusRing]
        let edges: Set<ColourRole> = [.cardRim, .cardHighlight, .cardEdge, .notEncryptedBadgeEdge, .localNoticeEdge, .glyphTileEdge, .reactionEdge, .hoverCardEdge]

        // Act
        let missing = ColourRole.allCases.filter { !edges.contains($0) && $0.definition.values.contains(nil) }
        let systemRoles = Set(ColourRole.allCases.filter(\.isSystemRole))
        let themeCounts = ThemeColourRole.allCases.map { FabricTheme.aubergine.colours[$0].all.count }

        // Assert
        #expect(missing.isEmpty, "\(missing)")
        #expect(systemRoles == system)
        #expect(themeCounts.allSatisfy { $0 == 4 })
        #expect(ColourRole.glassLabel.uniformSystemColour == .label)
    }

    /// 2.6.13's limits admit Slack's measured frame, list, card and selection and reject the first renders' glows,
    /// their selection, the old frost and warm card, and variant A's light field, pane and pill, each for the reasons
    /// the table gives.
    @Test func driftLimitsAdmitSlackAndRejectTheFirstRenders() {
        // Arrange
        let limits = FabricTheme.aubergine.driftLimits
        func judge(_ hex: UInt32, _ region: DriftRegion, _ mode: DriftMode) -> DriftVerdict {
            limits.limit(region, mode)?.judge(SRGBValue(hex: hex)) ?? .rejected([])
        }

        // Act
        let admitted = [
            judge(0x340F3B, .field, .dark), judge(0x370D3B, .field, .dark), judge(0x240525, .field, .dark), judge(0x190D1B, .listPane, .dark),
            judge(0x1B0E1F, .listPane, .dark), judge(0x211125, .listPane, .dark), judge(0x7D3886, .selectedRow, .dark),
            judge(0x49144A, .field, .light), judge(0x3A093B, .field, .light), judge(0x431043, .field, .light), judge(0x3A083B, .field, .light),
            judge(0x58285A, .listPane, .light), judge(0x502151, .listPane, .light), judge(0xFAEDFF, .selectedRow, .light),
            judge(0xF7ECFD, .selectedRow, .light),
        ]
        let neutral = [0x1A1D22, 0x222428, 0x34373C].map { limits.neutral.judge(SRGBValue(hex: $0)) }

        // Assert
        #expect(admitted.allSatisfy { $0 == .admitted }, "\(admitted)")
        #expect(neutral.allSatisfy { $0 == .admitted }, "\(neutral)")
        #expect(judge(0xE880D6, .field, .dark) == .rejected([.hue, .lightness, .chroma]))
        #expect(judge(0xD660AA, .field, .dark).rejectsHue)
        #expect(judge(0x8A3F96, .selectedRow, .dark) == .rejected([.lightness, .chroma]))
        #expect(judge(0x65266D, .field, .dark) == .rejected([.lightness, .chroma]))
        #expect(judge(0x3A1342, .listPane, .dark) == .rejected([.lightness, .chroma]))
        #expect(limits.neutral.judge(SRGBValue(hex: 0x211D24)) == .rejected([.hue]))
        #expect(judge(0x73307F, .field, .light) == .rejected([.lightness, .chroma]))
        #expect(judge(0xE880D6, .field, .light).rejectsLightnessAndChroma)
        #expect(judge(0xE1C5E4, .listPane, .light) == .rejected([.lightness]))
        #expect(judge(0x5B1F68, .selectedRow, .light) == .rejected([.chroma]))
    }

    /// The dark card, its hover, its body and metadata text and its composited hairline are neutral: chroma at most
    /// 0.015, and from 0.005 a hue from 220° to 290°; the dark card is chroma 0.009 at hue 256.
    @Test func darkCardIsNeutral() {
        // Arrange
        let card = FabricColor.resolved(.cardBackground, in: .dark)
        let samples = [
            card, FabricColor.resolved(.rowHover, in: .dark).over(card), FabricColor.resolved(.bodyText, in: .dark),
            FabricColor.resolved(.metaText, in: .dark), FabricColor.resolved(.hairline, in: .dark).over(card),
        ]

        // Act
        let verdicts = samples.map { FabricTheme.aubergine.driftLimits.neutral.judge($0) }

        // Assert
        #expect(verdicts.allSatisfy { $0 == .admitted }, "\(verdicts)")
        #expect(abs(card.oklch.chroma - 0.009) < 0.002 && abs(card.oklch.hue - 256) < 4, "\(card.oklch)")
    }

    /// Every dark value of `listSelected` has OKLCH lightness at most 0.469 and chroma at most 0.145, Slack's #7D3886
    /// plus 0.005 and 0.004.
    @Test func darkSelectionNoBrighterThanSlack() {
        // Arrange
        let values = [FabricTheme.aubergine.colours.listSelected.dark, FabricTheme.aubergine.colours.listSelected.darkIncreasedContrast]

        // Act
        let lch = values.compactMap { $0?.value.oklch }

        // Assert
        #expect(lch.count == 2)
        #expect(lch.allSatisfy { $0.lightness <= 0.469 && $0.chroma <= 0.145 }, "\(lch)")
    }

    /// Each dark mark of 2.6.13's table passes against its Slack reference (within ΔE00 3, or no more chroma and either
    /// no more lightness or a near-white), the increased-contrast value keeps the reference's chroma, the amber mention
    /// pill stays amber and subdued, and the first renders' values substituted in each fail.
    @Test func darkThemeMarksNoBrighterThanSlack() {
        // Arrange
        let theme = FabricTheme.aubergine
        let pane = ContrastRules.baseColour(.pane, in: .dark, theme: .aubergine)

        // Act
        let marks: [(ThemeColourRole, UInt32)] = [
            (.railBadge, 0xCC9ED6), (.listCountPill, 0xCDA1DB), (.listSelectedText, 0xEDBBF7), (.railGlyph, 0xFFEAFF), (.railDot, 0xFFEAFF),
            (.railRing, 0xFFEAFF),
        ]
        let results = marks.map { role, reference in
            (role, MarkBound.passes(theme.colours[role].dark?.value ?? .white(alpha: 0), reference: SRGBValue(hex: reference)),
             MarkBound.keepsChroma(theme.colours[role].darkIncreasedContrast?.value ?? .white(alpha: 0), reference: SRGBValue(hex: reference)))
        }
        let mention = (theme.colours.listMentionPill.dark?.value ?? .white(alpha: 0)).over(pane).oklch

        // Assert
        for (role, passes, keeps) in results {
            #expect(passes && keeps, "\(role)")
        }
        #expect(mention.hue >= 30 && mention.hue <= 100 && mention.chroma <= 0.06, "\(mention)")
        #expect(!MarkBound.passes(SRGBValue(hex: 0xE6B1F8), reference: SRGBValue(hex: 0xCDA1DB)))
        #expect(!MarkBound.passes(SRGBValue(hex: 0xE6B1F8), reference: SRGBValue(hex: 0xCC9ED6)))
        #expect(!MarkBound.passes(SRGBValue(hex: 0xD571CC), reference: SRGBValue(hex: 0xCC9ED6)))
        #expect(!MarkBound.passes(SRGBValue(hex: 0xD571CC), reference: SRGBValue(hex: 0xFFEAFF)))
        #expect(!MarkBound.passes(SRGBValue(hex: 0xF1D5F8), reference: SRGBValue(hex: 0xCC9ED6)))
        #expect(!MarkBound.passes(SRGBValue(hex: 0xFCD3FF), reference: SRGBValue(hex: 0xEDBBF7)))
        #expect(!MarkBound.passes(SRGBValue(hex: 0xF5CFF9), reference: SRGBValue(hex: 0xEDBBF7)))
    }

    /// `callStage` is Slack's huddle window aubergine (#4A154B, the mini window's) in all four values; the call roles give
    /// their dark value in light, since call windows are always dark, as Slack's huddle window is; no call role is a theme
    /// role, so the stage keeps Slack's huddle colour whatever theme the main window wears.
    @Test func callRolesKeepSlacksHuddleColoursInBothModes() {
        // Arrange
        let calls: [ColourRole] = [.callStage, .callBandLight, .callBandDark, .callControlOn, .callControlOff, .callControlOnGlyph, .callTileEdge, .callLeave]

        // Act
        let stage = DesignAppearance.allCases.map { FabricColor.resolved(.callStage, in: $0) }
        let lightIsDark = calls.map { FabricColor.resolved($0, in: .light) == FabricColor.resolved($0, in: .dark) }

        // Assert
        #expect(stage.allSatisfy { $0 == SRGBValue(hex: 0x4A154B) }, "\(stage)")
        #expect(lightIsDark.allSatisfy { $0 }, "\(lightIsDark)")
        #expect(calls.allSatisfy { ThemeColourRole(rawValue: $0.rawValue) == nil })
    }

    /// Every registered pair of 2.6.12 meets its ratio in all four appearances (the pane and the field evaluated by
    /// `FieldPainter` at their lightest pixel), with exactly [D24]'s two exemptions: muted rows at 3:1 (4.5:1 under
    /// Increase Contrast), and the dark selected pill against the pane, which is no pair.
    @Test func textPairsMeetContrast() {
        // Arrange
        let pairs = ContrastRules.pairs

        // Act
        let failures = pairs.flatMap { pair in
            DesignAppearance.allCases.filter { !ContrastRules.meets(pair, in: $0, theme: .aubergine) }.map {
                "\(pair.what) in \($0): \(ContrastRules.ratio(of: pair, in: $0, theme: .aubergine))"
            }
        }
        let selectedPill = FabricColor.resolved(.listSelected, in: .dark, theme: .aubergine).contrast(with: ContrastRules.baseColour(.pane, in: .dark, theme: .aubergine))

        // Assert
        #expect(failures.isEmpty, "\(failures)")
        #expect(pairs.filter { $0.kind == .muted }.count == 1)
        #expect(!pairs.contains { $0.text == .theme(.listSelected) })
        #expect(selectedPill < 3)
    }

    /// Aubergine is the default and the only built-in theme; another theme is only one the person brought in, chosen in
    /// Settings › Appearance (D41, principle 18, 2.7.6): a running theme starts at Aubergine, Appearance's pop-up starts
    /// on "Aubergine (default)" with nothing brought in, and no string of the string table, where the menus' titles
    /// live, names or chooses a theme, so no menu or command chooses one.
    @MainActor
    @Test func builtInThemeIsTheDefault() throws {
        // Arrange
        let table = try String(contentsOf: SpecTables.repositoryRoot.appending(path: "Localization/en.strings"), encoding: .utf8)

        // Act
        let running = RunningTheme()
        let pane = ThemeSettingsModel(actions: .inert)
        let entries = table.components(separatedBy: "\n").filter { $0.hasPrefix("\"") }
        let choosing = entries.filter { line in ["Theme", "Themes", "Sidebar Theme", "Aubergine"].contains { line.localizedCaseInsensitiveContains($0) } }

        // Assert
        #expect(running.theme == .aubergine && running.changes == 0)
        #expect(pane.chosen == nil && pane.listings.isEmpty && ThemePaneCopy.builtIn == "Aubergine (default)")
        #expect(!entries.isEmpty)
        #expect(choosing.isEmpty, "\(choosing)")
    }
}

/// 2.6.13's bound on the theme's dark marks.
enum MarkBound {
    /// Whether `value` passes against `reference`: within ΔE00 3, or with no more chroma and either no more lightness
    /// or a chroma of at most 0.03 (a near-white).
    static func passes(_ value: SRGBValue, reference: SRGBValue) -> Bool {
        if value.deltaE2000(to: reference) <= 3 {
            return true
        }
        let mark = value.oklch, slack = reference.oklch
        return mark.chroma <= slack.chroma && (mark.lightness <= slack.lightness || mark.chroma <= 0.03)
    }

    /// Whether an increased-contrast value keeps at most the reference's chroma.
    static func keepsChroma(_ value: SRGBValue, reference: SRGBValue) -> Bool {
        value.oklch.chroma <= reference.oklch.chroma + 0.0005
    }
}

extension DriftVerdict {
    /// Whether the verdict rejects for hue among other reasons.
    var rejectsHue: Bool {
        if case .rejected(let reasons) = self { reasons.contains(.hue) } else { false }
    }

    /// Whether the verdict rejects for lightness and chroma.
    var rejectsLightnessAndChroma: Bool {
        if case .rejected(let reasons) = self { reasons.contains(.lightness) && reasons.contains(.chroma) } else { false }
    }
}

/// A theme for tests: the Aubergine record with every colour replaced by a distinct test colour.
enum TestTheme {
    /// The record with distinct colours, its field, wash and limits unchanged.
    static func distinct() -> FabricTheme {
        let data = (try? JSONEncoder().encode(FabricTheme.aubergine)) ?? Data()
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], var colours = object["colours"] as? [String: Any] else {
            return .aubergine
        }
        var counter: UInt32 = 0x10_2030
        for role in colours.keys.sorted() {
            var values: [String: Any] = [:]
            for column in ["light", "dark", "lightIC", "darkIC"] {
                counter &+= 0x01_0307
                values[column] = "#" + String(counter & 0xFF_FFFF, radix: 16, uppercase: true).leftPadded(to: 6)
            }
            colours[role] = values
        }
        object["colours"] = colours
        object["name"] = "Test"
        guard let encoded = try? JSONSerialization.data(withJSONObject: object), let theme = try? JSONDecoder().decode(FabricTheme.self, from: encoded) else {
            return .aubergine
        }
        return theme
    }
}

extension String {
    /// The string with zeros before it up to `width` characters.
    func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: "0", count: width - count) + self
    }
}
