import FabricUI
import Foundation
import Testing

/// Themes a person brings in as JSON (the owner's decision of 2026-11-17; DESIGN.md 2.7.6): Aubergine written as a theme
/// file reads back to the same file and passes its own contrast check; the published schema is the format's own;
/// every problem of a file is named by its line, Fabric's own colours by why; hostile files are refused before they
/// cost anything; and a pair under 2.6.12's floor is named with the role that would move and its nearest passing
/// colour, which the person may take, and which the stored theme then records.
@Suite
struct ThemeImportTests {
    /// Aubergine's file reads back without a problem to a theme whose file is the same text, every colour at byte
    /// precision.
    @Test func aubergineRoundTripsThroughItsFile() {
        // Arrange
        let text = ImportedTheme.aubergine.json()

        // Act
        let reading = ThemeFile.read(Array(text.utf8))

        // Assert
        #expect(reading.problems == [], "\(reading.problems)")
        #expect(reading.theme?.json() == text)
        #expect(reading.theme?.palettes[.dark]?.colours.count == ImportedTheme.aubergine.palettes[.dark]?.colours.count)
        #expect((reading.theme?.palettes[.dark]?.colours.count ?? 0) > 80)
        #expect(text.contains("\"listSelected\": \"#7D3886\""))
        #expect(text.contains("\"railCreateFill\": \"#FFFFFF38\""))
        #expect(Self.differences(ImportedTheme.aubergine, reading.theme) == [])
    }

    /// The roles whose colour, alpha included, differs at byte precision between `expected` and `read`, and the roles
    /// one has and the other lacks.
    static func differences(_ expected: ImportedTheme, _ read: ImportedTheme?) -> [String] {
        var differing: [String] = []
        for appearance in ThemeAppearance.allCases {
            let source = expected.palettes[appearance]?.colours ?? [:]
            let back = read?.palettes[appearance]?.colours ?? [:]
            for role in Set(source.keys).union(back.keys).sorted() {
                guard let one = source[role], let other = back[role] else {
                    differing.append("\(appearance.rawValue) \(role) missing")
                    continue
                }
                let bytes = { (colour: SRGBValue) in [colour.red, colour.green, colour.blue, colour.alpha].map { Int(($0 * 255).rounded()) } }
                if bytes(one) != bytes(other) {
                    differing.append("\(appearance.rawValue) \(role)")
                }
            }
        }
        return differing
    }

    /// Aubergine's own file passes the check a person's theme takes: the check refuses nothing Fabric draws today.
    @Test func aubergineFilePassesTheContrastCheck() {
        // Arrange
        let theme = ImportedTheme.aubergine

        // Act
        let failures = ThemeContrast.failures(of: theme)

        // Assert
        #expect(failures == [], "\(failures)")
    }

    /// The schema in the repository is the one the code publishes, and its palette lists exactly the roles a theme may
    /// set: none of Fabric's own.
    @Test func publishedSchemaIsTheFormatsOwn() throws {
        // Arrange
        let url = SpecTables.repositoryRoot.appending(path: "docs/design/themes/fabric-theme-1.schema.json")

        // Act
        let published = try String(contentsOf: url, encoding: .utf8)
        let own = ThemeSchema.document()

        // Assert
        #expect(published == own, "write the published schema as ThemeSchema.document() gives it:\n\(own)")
        #expect(!own.contains("\"listFailure\""))
        #expect(!own.contains("\"presenceOnline\""))
        #expect(own.contains("\"bodyText\": {\"$ref\": \"#/$defs/colour\"}"))
        #expect(own.contains("\"listSelected\": {\"$ref\": \"#/$defs/colour\"}"))
    }

    /// Each problem of a file is named by its line, in the file's order, Fabric's own colour with why: an unknown role,
    /// the red of a message not delivered, a colour written otherwise, a number, a nested value, a key the format does
    /// not have, and a `$schema` this Fabric does not read. The theme is refused.
    @Test func eachProblemIsNamedByItsLine() {
        // Arrange
        let file = """
            {
              "$schema": "https://example.org/theme",
              "version": 1,
              "name": "Harbour",
              "dark": {
                "bodyTextt": "#EEEEEE",
                "listFailure": "#FF0000",
                "link": "blue",
                "metaText": 12,
                "rowHover": {"colour": "#222222"},
                "cardBackground": "#1B1E22"
              },
              "url": "https://example.org/more"
            }
            """

        // Act
        let reading = ThemeFile.read(Array(file.utf8))

        // Assert
        #expect(reading.theme == nil)
        #expect(
            reading.problems.map(\.description) == [
                "line 2: “$schema” must be “fabric-theme-1”",
                "line 6: there is no colour role named “bodyTextt”",
                "line 7: “listFailure” is Fabric's own colour: it is the red that marks what was not delivered and what cannot be undone",
                "line 8: “link” must be a colour written #RRGGBB or #RRGGBBAA",
                "line 9: “metaText” must be a colour written #RRGGBB or #RRGGBBAA",
                "line 10: “rowHover” must be a colour written #RRGGBB or #RRGGBBAA",
                "line 13: “url” is not part of a theme file",
            ], "\(reading.problems)")
    }

    /// Hostile files cost nothing and are refused: one over 64 KB before it is parsed, bytes that are not JSON, a
    /// top level that is not an object, a palette value nested ten thousand deep, keys written twice, values of the
    /// wrong type, and a name on two lines.
    @Test func hostileFilesAreRefused() {
        // Arrange
        let huge = Array(("{\"name\": \"" + String(repeating: "a", count: 70_000) + "\"}").utf8)
        let binary: [UInt8] = [0xFF, 0xFE, 0x00, 0x7B, 0x01]
        let deep = Array(("{\"$schema\": \"fabric-theme-1\", \"version\": 1, \"name\": \"Deep\", \"dark\": {\"bodyText\": "
            + String(repeating: "[", count: 10_000) + String(repeating: "]", count: 10_000) + "}}").utf8)
        let twice = Array(##"{"$schema": "fabric-theme-1", "version": 1, "name": "Twice", "dark": {"link": "#4A9EFF", "link": "#4A9EFF"}}"##.utf8)
        let types = Array(##"{"$schema": "fabric-theme-1", "version": "1", "name": 7, "light": ["#FFFFFF"]}"##.utf8)
        let twoLines = Array("{\"$schema\": \"fabric-theme-1\", \"version\": 1, \"name\": \"Two\\nLines\", \"dark\": {\"link\": \"#4A9EFF\"}}".utf8)

        // Act
        let readings = [huge, binary, Array("[1, 2]".utf8), deep, twice, types, twoLines].map(ThemeFile.read)

        // Assert
        #expect(readings.allSatisfy { $0.theme == nil })
        #expect(readings[0].problems.map(\.description) == ["line 1: the file is larger than 64 KB, which no theme needs"])
        #expect(readings[1].problems.map(\.message) == ["this is not a JSON document"])
        #expect(readings[2].problems.map(\.message) == ["a theme file is one JSON object"])
        #expect(readings[3].problems.map(\.message) == ["“bodyText” must be a colour written #RRGGBB or #RRGGBBAA"])
        #expect(readings[4].problems.map(\.message) == ["“dark” writes a key twice"])
        #expect(
            readings[5].problems.map(\.message) == [
                "this Fabric reads version 1 of the theme file", "“name” must be text", "“light” must be an object of role names and colours",
            ])
        #expect(readings[6].problems.map(\.message) == ["“name” must be 1 to 60 characters on one line"])
    }

    /// A dark palette whose body text is too dark for the card fails 2.6.12's 7:1, named with its line, the role that
    /// would move and its nearest passing colour; taking it gives a theme that passes, keeps the colour's hue, records
    /// the change, and writes it to the file, which reads back the same.
    @Test func aPairUnderItsFloorOffersTheNearestPassingColour() throws {
        // Arrange
        let file = """
            {
              "$schema": "fabric-theme-1",
              "version": 1,
              "name": "Low Tide",
              "dark": {
                "bodyText": "#5A6470"
              }
            }
            """
        let reading = ThemeFile.read(Array(file.utf8))
        let theme = try #require(reading.theme)

        // Act
        let failures = ThemeContrast.failures(of: theme, lines: reading.lines)
        let adjusted = ThemeContrast.adjusting(theme, failures)
        let after = ThemeContrast.failures(of: adjusted)
        let written = adjusted.json()
        let reread = ThemeFile.read(Array(written.utf8))

        // Assert
        let first = try #require(failures.first)
        #expect(failures.allSatisfy { $0.role == "bodyText" && $0.line == 6 && $0.appearance == .dark })
        #expect(first.description.hasPrefix("line 6: dark: body text on the card is "))
        let nearest = try #require(first.nearest)
        #expect(abs(nearest.oklch.hue - (ThemeColourText.colour("#5A6470")?.oklch.hue ?? 0)) < 2)
        #expect(after == [], "\(after)")
        #expect(adjusted.adjustments == [ThemeAdjustment(appearance: .dark, role: "bodyText", from: try #require(ThemeColourText.colour("#5A6470")))])
        #expect(written.contains("\"adjusted\": ["))
        #expect(reread.problems == [] && reread.theme == adjusted)
    }

    /// A surface the theme sets is checked against Fabric's own colours on it: a mid-grey card in light leaves the red of
    /// a message not delivered under its floor, and the card, which the theme set, is the role that would move.
    @Test func aSurfaceTheThemeSetsKeepsFabricsOwnColoursReadable() throws {
        // Arrange
        let file = ##"{"$schema": "fabric-theme-1", "version": 1, "name": "Slate Card", "light": {"cardBackground": "#8A8A8A"}}"##
        let theme = try #require(ThemeFile.read(Array(file.utf8)).theme)

        // Act
        let failures = ThemeContrast.failures(of: theme)

        // Assert
        #expect(failures.contains { $0.what == "Not delivered on the card" && $0.role == "cardBackground" })
        #expect(failures.allSatisfy { $0.role == "cardBackground" })
    }
}
