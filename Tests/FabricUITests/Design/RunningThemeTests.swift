import AppKit
import FabricUI
import Foundation
import Observation
import FabricTestScratch
import FabricTestScratchTesting
import Synchronization
import Testing

/// A theme the person brought in, as the running app draws it and Appearance offers it (DESIGN.md 2.7.6): its colours in
/// light and dark and Fabric's own under Increase Contrast; a running theme that tells its observers of each change and
/// of nothing else; and Appearance's model, which refuses a file by line, offers the nearest passing colour per pair
/// before a theme is kept, exports the same file and removes a theme. None of these tests changes the process's running
/// theme, which other suites' drawings read.
@Suite(.scratchDirectory)
struct RunningThemeTests {
    /// The made-up example theme in the repository.
    static var harbour: ImportedTheme {
        get throws {
            let url = SpecTables.repositoryRoot.appending(path: "docs/design/themes/harbour.example.json")
            return try #require(ThemeFile.read([UInt8](try Data(contentsOf: url))).theme)
        }
    }

    /// Harbour's theme roles take its colours in light and dark and Aubergine's under Increase Contrast; the roles it
    /// leaves out keep Aubergine's four values; its field is flat from `field` to `fieldEnd` without Aubergine's glows,
    /// its list pane one opaque fill; the content role it sets is named as not applied; and it passes its own checks.
    @Test func aBroughtInThemeAppliesInLightAndDarkAndLeavesIncreaseContrastFabricsOwn() throws {
        // Arrange
        let harbour = try Self.harbour
        let aubergine = FabricTheme.aubergine

        // Act
        let applied = harbour.applied
        let theme = applied.theme
        let selected = theme.colour(.listSelected)
        let lightField = theme.field.base.light

        // Assert
        #expect(selected.light == ThemeColourText.colour("#E5F3FF") && selected.dark == ThemeColourText.colour("#005790"))
        #expect(selected.lightIncreasedContrast == aubergine.colour(.listSelected).lightIncreasedContrast)
        #expect(selected.darkIncreasedContrast == aubergine.colour(.listSelected).darkIncreasedContrast)
        #expect(theme.colour(.railGlyph) == aubergine.colour(.railGlyph) && theme.colour(.listText) == aubergine.colour(.listText))
        #expect(lightField.stops.map(\.colour.value) == [ThemeColourText.colour("#002C54"), ThemeColourText.colour("#002043")].compactMap { $0 })
        #expect(lightField.angle == aubergine.field.base.light.angle)
        #expect(theme.field.lifts.light.isEmpty && theme.field.lifts.dark.isEmpty)
        #expect(theme.field.base.lightIncreasedContrast == aubergine.field.base.lightIncreasedContrast)
        #expect(theme.field.base.darkIncreasedContrast == aubergine.field.base.darkIncreasedContrast)
        #expect(theme.listWash.light == .opaque(ThemeColour(0x003A60)) && theme.listWash.dark == .opaque(ThemeColour(0x061726)))
        #expect(theme.listWash.lightIncreasedContrast == aubergine.listWash.lightIncreasedContrast)
        #expect(applied.notApplied == ["link"])
        #expect(theme.contentColour(.link, in: .light) == nil && theme.contentColour(.bodyText, in: .light) == nil)
        #expect(theme.name == "Harbour")
        #expect(ThemeContrast.failures(of: harbour) == [])
    }

    /// While Increase Contrast is on and a brought-in theme is chosen, the pane says in one line that Fabric shows its own
    /// high-contrast colours, and every theme role resolves to Aubergine's high-contrast value; with it off the line is
    /// gone and the theme's colours come back, from the same running theme, with no relaunch. Aubergine chosen has no
    /// line in either.
    @Test func increaseContrastSaysFabricShowsItsOwnColoursAndTheThemeComesBack() throws {
        // Arrange
        let listing = ThemeListing(id: 1, theme: try Self.harbour)
        let theme = listing.applied.theme

        // Act
        let on = ThemePaneCopy.lines(under: listing, contrast: .increased)
        let off = ThemePaneCopy.lines(under: listing, contrast: .standard)
        let builtIn = [ThemePaneCopy.lines(under: nil, contrast: .increased), ThemePaneCopy.lines(under: nil, contrast: .standard)]
        let resolved = { (appearances: [DesignAppearance], theme: FabricTheme) in
            ThemeColourRole.allCases.flatMap { role in appearances.map { FabricColor.resolved(role, in: $0, theme: theme) } }
        }
        let high = DesignAppearance.allCases.filter(\.isHighContrast), standard = DesignAppearance.allCases.filter { !$0.isHighContrast }

        // Assert
        #expect(on == ["Increase Contrast is on, so Fabric is showing its own high-contrast colours.", "Fabric doesn't apply 1 colour of this theme yet: “link”."])
        #expect(off == ["Fabric doesn't apply 1 colour of this theme yet: “link”."])
        #expect(builtIn == [[], []])
        #expect(resolved(high, theme) == resolved(high, .aubergine))
        #expect(resolved(standard, theme) != resolved(standard, .aubergine))
        #expect(FabricColor.resolved(.listSelected, in: .light, theme: theme) == ThemeColourText.colour("#E5F3FF"))
    }

    /// Every content role a theme sets reaches the drawing (piece 3 of R11): through `FabricColor`, as every view asks
    /// for a colour, a content role takes the theme's colour in light and dark, Fabric's own under Increase Contrast and
    /// where the theme leaves it out; a role the table draws nothing for in light draws once the theme gives it one; and
    /// the contrast rules read the theme they are given.
    @Test func everyContentRoleAThemeSetsReachesTheDrawing() throws {
        // Arrange
        let harbour = try Self.harbour.applied.theme
        let settable = ThemeRoleCatalog.settable.compactMap { role -> ColourRole? in
            if case .content(let content) = role { content } else { nil }
        }
        let painted = settable.filter { $0.definition.value(in: .light) == nil }.first
        var record = try JSONSerialization.jsonObject(with: JSONEncoder().encode(FabricTheme.aubergine)) as? [String: Any] ?? [:]
        let every = Dictionary(uniqueKeysWithValues: settable.enumerated().map { index, role in
            (role.rawValue, ["light": ThemeColour(UInt32(0x102030 + index * 0x0103)).text, "dark": ThemeColour(UInt32(0x203040 + index * 0x0103)).text, "lightIC": NSNull(), "darkIC": NSNull()] as [String: Any])
        })
        record["content"] = every
        let test = try JSONDecoder().decode(FabricTheme.self, from: JSONSerialization.data(withJSONObject: record))

        // Act
        let light = FabricTheme.$bound.withValue(test) { settable.map { FabricColor.resolved($0, in: .light) } }
        let dark = FabricTheme.$bound.withValue(test) { settable.map { FabricColor.resolved($0, in: .dark) } }
        let high = FabricTheme.$bound.withValue(test) { settable.map { FabricColor.resolved($0, in: .highContrastDark) } }
        let link = FabricTheme.$bound.withValue(harbour) { [FabricColor.resolved(.link, in: .light), FabricColor.resolved(.bodyText, in: .light)] }
        let meadow = try #require(ThemeFile.read([UInt8](try Data(contentsOf: SpecTables.repositoryRoot.appending(path: "docs/design/themes/meadow.example.json")))).theme)
        let card = FabricTheme.$bound.withValue(meadow.applied.theme) { FabricColor.resolved(.cardBackground, in: .light) }
        let drawsBefore = painted.map { FabricColor.draws($0, in: .light) }
        let drawsAfter = FabricTheme.$bound.withValue(test) { painted.map { FabricColor.draws($0, in: .light) } }

        // Assert
        #expect(settable.count > 100)
        #expect(light == settable.indices.map { SRGBValue(hex: UInt32(0x102030 + $0 * 0x0103)) })
        #expect(dark == settable.indices.map { SRGBValue(hex: UInt32(0x203040 + $0 * 0x0103)) })
        #expect(high == settable.map { FabricColor.resolved($0, in: .highContrastDark, theme: .aubergine) })
        #expect(link == [FabricColor.resolved(.link, in: .light, theme: .aubergine), FabricColor.resolved(.bodyText, in: .light, theme: .aubergine)])
        #expect(card == SRGBValue(hex: 0xFFFEF9))
        #expect(drawsBefore == false && drawsAfter == true, "\(String(describing: painted))")
    }

    /// The second made-up example theme, Meadow, passes every pair of its own check and sets the card and its text, which
    /// the window then draws in its colours.
    @Test func meadowPassesItsChecksAndSetsTheCardsColours() throws {
        // Arrange
        let url = SpecTables.repositoryRoot.appending(path: "docs/design/themes/meadow.example.json")
        let reading = ThemeFile.read([UInt8](try Data(contentsOf: url)))
        let meadow = try #require(reading.theme, "\(reading.problems)")

        // Act
        let failures = ThemeContrast.failures(of: meadow, lines: reading.lines)
        let theme = meadow.applied.theme

        // Assert
        #expect(failures == [], "\(failures)")
        #expect(meadow.applied.notApplied == ["link"])
        #expect(theme.contentColour(.cardBackground, in: .light) == SRGBValue(hex: 0xFFFEF9))
        #expect(theme.contentColour(.cardBackground, in: .dark) == SRGBValue(hex: 0x171C18))
        #expect(FabricColor.resolved(.bodyText, in: .light, theme: theme) == SRGBValue(hex: 0x1C241B))
    }

    /// A running theme starts at Aubergine, counts a change only when the theme differs, and tells an observer of the
    /// theme (a SwiftUI body that resolved a colour) of each change; a theme bound for a drawing wins inside it.
    @Test func aRunningThemeTellsItsObserversOfEachChange() throws {
        // Arrange
        let running = RunningTheme()
        let harbour = try Self.harbour.applied.theme
        let meadowFile = try Data(contentsOf: SpecTables.repositoryRoot.appending(path: "docs/design/themes/meadow.example.json"))
        let meadow = try #require(ThemeFile.read([UInt8](meadowFile)).theme).applied.theme
        let told = Told()
        withObservationTracking {
            running.observe()
        } onChange: {
            told.mark()
        }

        // Act
        let unchanged = running.replace(with: .aubergine)
        let changed = running.replace(with: harbour)
        let again = running.replace(with: harbour)
        let afterHarbour = (changes: running.changes, theme: running.theme, card: running.content(.cardBackground, in: .light))
        let bound = FabricTheme.$bound.withValue(harbour) { FabricTheme.current }
        running.replace(with: meadow)
        let card = [running.content(.cardBackground, in: .light), running.content(.cardBackground, in: .highContrastLight), running.content(.bodyText, in: .dark)]

        // Assert
        #expect(!unchanged && changed && !again)
        #expect(afterHarbour.changes == 1 && afterHarbour.theme == harbour && afterHarbour.card == nil)
        #expect(told.count == 1)
        #expect(bound == harbour)
        #expect(card == [SRGBValue(hex: 0xFFFEF9), nil, SRGBValue(hex: 0xD2D9D1)])
    }

    /// Switching a running theme redraws every view of every window it is given once, as a change of appearance does,
    /// and moves none of them; switching to the theme it already draws redraws nothing. The field's state reads the theme
    /// at each draw, so a field made before a change draws the new theme.
    @MainActor
    @Test func switchingRedrawsEveryViewOfEveryWindowOnceAndInPlace() throws {
        // Arrange
        let harbour = try Self.harbour.applied.theme
        let running = RunningTheme()
        let windows = (0..<2).map { _ in CountingWindow() }
        let frames = windows.map(\.frames)
        let state = FieldState(options: .fixed(.standard))

        // Act
        let switched = running.switchTo(harbour, windows: windows.map(\.window))
        let counts = windows.map(\.counts)
        let again = running.switchTo(harbour, windows: windows.map(\.window))
        let countsAgain = windows.map(\.counts)
        let fieldTheme = FabricTheme.$bound.withValue(harbour) { state.theme }

        // Assert
        #expect(switched && !again)
        #expect(counts.allSatisfy { $0 == [1, 1, 1] }, "\(counts)")
        #expect(countsAgain == counts)
        #expect(windows.map(\.frames) == frames)
        #expect(windows.allSatisfy { $0.views.allSatisfy(\.needsDisplay) })
        #expect(fieldTheme == harbour)
    }

    /// Copy Schema and Save Schema… both give the published schema (`docs/design/themes/fabric-theme-1.schema.json`):
    /// Copy hands exactly its text to the pasteboard; Save offers "fabric-theme-1.schema.json" in a JSON panel and
    /// writes exactly that text to the chosen file; a file that cannot be written leaves the notice and nothing; Cancel
    /// writes nothing and says nothing.
    @MainActor
    @Test func schemaButtonsGiveThePublishedSchema() throws {
        // Arrange
        let published = try String(contentsOf: SpecTables.repositoryRoot.appending(path: "docs/design/themes/fabric-theme-1.schema.json"), encoding: .utf8)
        let folder = try TestScratch.newFolder(named: "theme-schema")
        let saved = folder.appending(path: "fabric-theme-1.schema.json")
        let blocked = folder.appending(path: "missing/fabric-theme-1.schema.json")
        let actions = RecordedThemeActions()
        let model = ThemeSettingsModel(actions: actions.actions)

        // Act
        model.copySchema()
        actions.schemaDestination = nil
        model.saveSchema()
        let afterCancel = (files: try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)), notice: model.notice)
        actions.schemaDestination = blocked
        model.saveSchema()
        let afterBlocked = model.notice
        actions.schemaDestination = saved
        model.saveSchema()
        let written = try String(contentsOf: saved, encoding: .utf8)

        // Assert
        #expect(actions.copied == [published])
        #expect(afterCancel.files.isEmpty && afterCancel.notice == nil)
        #expect(afterBlocked == "Fabric couldn't write the schema file there.")
        #expect(!FileManager.default.fileExists(atPath: blocked.path(percentEncoded: false)))
        #expect(written == published)
        #expect(model.notice == nil)
        #expect(actions.schemaNames == Array(repeating: "fabric-theme-1.schema.json", count: 3))
        #expect(actions.offeredNames.isEmpty)
    }

    /// A file that fails the format's checks opens the sheet with each problem by line and keeps nothing; one whose pairs
    /// are under their floor opens it with each pair, keeps nothing until every pair passes, and once the person took
    /// the nearest colour of each, keeps the adjusted theme with each moved role recorded.
    @MainActor
    @Test func aThemeIsKeptOnlyOnceItPassesAndARefusedFileIsNamedByLine() throws {
        // Arrange
        let actions = RecordedThemeActions()
        let model = ThemeSettingsModel(actions: actions.actions)
        let refused = Array(##"{"$schema": "fabric-theme-1", "version": 1, "name": "Two", "dark": {"bodyTextt": "#EEEEEE", "listFailure": "#FF0000"}}"##.utf8)
        let lowTide = Array(##"{"$schema": "fabric-theme-1", "version": 1, "name": "Low Tide", "light": {"listPane": "#8A8A8A"}}"##.utf8)

        // Act
        model.review(refused, file: "two.json")
        let refusal = model.review
        model.closeReview()
        model.review(lowTide, file: "low-tide.json")
        guard case .contrast(let first) = model.review else {
            Issue.record("the sheet does not show the pairs: \(String(describing: model.review))")
            return
        }
        model.addReviewed()
        let keptEarly = actions.kept.count
        var rounds = 0
        while case .contrast(let review) = model.review, let failure = review.remaining.first(where: { $0.nearest != nil }), rounds < 50 {
            model.takeNearest(failure)
            rounds += 1
        }
        guard case .contrast(let last) = model.review else {
            Issue.record("the sheet closed before Add Theme")
            return
        }
        model.addReviewed()

        // Assert
        guard case .refused(let file, let problems) = refusal else {
            Issue.record("the refused file opens no refusal: \(String(describing: refusal))")
            return
        }
        #expect(file == "two.json")
        #expect(problems.map(\.line) == [1, 1] && problems.count == 2)
        #expect(!first.remaining.isEmpty && first.remaining.allSatisfy { $0.role == "listPane" })
        #expect(keptEarly == 0)
        #expect(last.remaining.isEmpty)
        #expect(model.review == nil)
        let kept = try #require(actions.kept.first)
        #expect(actions.kept.count == 1)
        #expect(kept.adjustments.map(\.role) == ["listPane"])
        #expect(ThemeContrast.failures(of: kept) == [])
    }

    /// With a brought-in theme chosen, Export… writes the same file the theme reads from, Remove removes that theme, and
    /// the pop-up's first item chooses Aubergine.
    @MainActor
    @Test func exportWritesTheSameFileAndRemoveAndAubergineAreOneClickAway() throws {
        // Arrange
        let harbour = try Self.harbour
        let destination = try TestScratch.newFolder(named: "theme-export").appending(path: "Harbour.json")
        let actions = RecordedThemeActions(destination: destination)
        let model = ThemeSettingsModel(actions: actions.actions)
        model.show([ThemeListing(id: 7, theme: harbour)], chosen: 7)

        // Act
        model.exportChosen()
        let written = try String(contentsOf: destination, encoding: .utf8)
        model.removeChosen()
        model.choose(index: 0)

        // Assert
        #expect(actions.offeredNames == ["Harbour.json"])
        #expect(written == harbour.json())
        #expect(ThemeFile.read(Array(written.utf8)).theme == harbour)
        #expect(actions.removed == [7])
        #expect(actions.chosen == [nil])
    }
}

/// How often an observation fired.
private final class Told: Sendable {
    /// The times told.
    private let told = Mutex(0)

    /// One more.
    func mark() {
        told.withLock { $0 += 1 }
    }

    /// The times told.
    var count: Int {
        told.withLock { $0 }
    }
}

/// Theme actions that record what the model asked for and answer the export panel with a fixed file.
@MainActor
private final class RecordedThemeActions {
    /// The themes kept.
    var kept: [ImportedTheme] = []
    /// The ids removed.
    var removed: [Int64] = []
    /// The choices.
    var chosen: [Int64?] = []
    /// The names the export panel offered.
    var offeredNames: [String] = []
    /// The names the schema's JSON save panel offered.
    var schemaNames: [String] = []
    /// The texts put on the pasteboard.
    var copied: [String] = []
    /// Where an export writes.
    let destination: URL?
    /// Where Save Schema… writes; nil answers as Cancel does.
    var schemaDestination: URL?

    /// Actions answering exports with `destination`.
    init(destination: URL? = nil) {
        self.destination = destination
    }

    /// The model's actions.
    var actions: ThemeSettingsActions {
        ThemeSettingsActions(
            chooseFile: { chosen in chosen(nil) },
            chooseDestination: { [weak self] name, chosen in
                self?.offeredNames.append(name)
                chosen(self?.destination)
            },
            write: { [weak self] change, done in
                switch change {
                case .keep(let theme, _): self?.kept.append(theme)
                case .choose(let id): self?.chosen.append(id)
                case .remove(let id): self?.removed.append(id)
                }
                done(true)
            },
            chooseSchemaDestination: { [weak self] name, chosen in
                self?.schemaNames.append(name)
                chosen(self?.schemaDestination)
            },
            copyText: { [weak self] text in self?.copied.append(text) })
    }
}

/// An offscreen window of three nested views that count how often they were told their appearance changed.
@MainActor
private final class CountingWindow {
    /// The window, never ordered in.
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
    /// The views, outermost first.
    let views = [CountingView(frame: CGRect(x: 0, y: 0, width: 400, height: 300)), CountingView(frame: CGRect(x: 20, y: 20, width: 200, height: 100)),
        CountingView(frame: CGRect(x: 4, y: 4, width: 50, height: 20))]

    /// A window holding its views, each in the one before it, counts cleared.
    init() {
        window.isReleasedWhenClosed = false
        window.contentView = views[0]
        views[0].addSubview(views[1])
        views[1].addSubview(views[2])
        window.displayIfNeeded()
        views.forEach { $0.told = 0 }
    }

    /// How often each view was told, outermost first.
    var counts: [Int] {
        views.map(\.told)
    }

    /// Each view's frame, outermost first.
    var frames: [CGRect] {
        views.map(\.frame)
    }
}

/// A view that counts `viewDidChangeEffectiveAppearance()`.
@MainActor
private final class CountingView: NSView {
    /// The times told.
    var told = 0

    /// Counts.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        told += 1
    }
}
