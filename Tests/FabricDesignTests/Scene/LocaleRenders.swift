import AppKit
import FabricComponents
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSearch
import FabricStrings
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Set G (DESIGN.md 5.3, 4.6; PLAN W13.2's locale suite): the main window in S1 and S4, Settings on Messages & Media and
/// the sign-in server step, light, in German (`de_DE`, the long strings) and Arabic (`ar`, right to left), each locale in
/// a child process of its own that takes the locale, its language's string table and its layout direction before
/// anything reads them (`LocaleChild`). The tables are the app's base keys in German and Arabic for the words these
/// states show (`Tests/FabricDesignTests/Fixtures/Locales`), loaded by the production `L10nResolver.main` from the
/// child's `Bundle.main` as the shipped app loads `Contents/Resources/<language>.lproj`; Settings and the sign-in
/// pages take their words from `Localization/en.strings` like the main window (ES 1.8.13).
///
/// Every render is checked for what a long string or the other direction breaks (`TextFitAudit`): none of the locale's
/// words wider than its view (cut or truncated) or taller than it, no text drawn outside where its view shows or squeezed
/// to nothing, no text over another (a label inside a field and the field's value among them), and no system row's
/// sentence whose words ran together; and each state is checked to draw its own words in the locale's language
/// (`LocaleState.keys`), so a state still in English cannot pass as judged. Hosted SwiftUI's texts (Settings' title, its
/// close button and the Messages & Media pane) are checked for overlaps, the window and the 1 pt minimum by their
/// elements' frames, not for truncation or a cut inside the window: their elements give no font to measure them at
/// (`TextFitAudit`; owned by the follow-up named in PLAN W13.2's note). The renders and their sidecars go to the critic
/// with the rubric of 5.6.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LocaleRenders {
    /// Each locale's child renders the four states and finds none of the locale's words that does not fit, no text
    /// unseen or over another, and no system row's sentence whose words ran together (in Arabic, a space measured alone counted nothing, so "Ben Ortiz" drew as "BenOrtiz");
    /// every state draws its words from the locale's table, the process ran in the locale's layout direction, and each
    /// render's sidecar names its set and state.
    @Test(arguments: RenderLocale.allCases)
    func localeRendersFitEveryText(_ locale: RenderLocale) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "locale-\(locale.rawValue)")

        // Act
        let child = try await LocaleChild.run(locale, into: folder.url)
        // Assert
        try #require(child.status == 0, "\(child.log)")
        let report = try LocaleRenderReport.read(locale, in: folder.url)
        #expect(report.direction == (locale.direction == .rightToLeft ? "rightToLeft" : "leftToRight"))
        #expect(report.untranslated.isEmpty, "\(locale.identifier): states that do not draw the \(locale.table) table's words:\n\(report.untranslated.joined(separator: "\n"))")
        #expect(Set(report.renders) == Set(LocaleRendersChild.states.map(\.name)), "\(report.renders)")
        #expect(report.findings.isEmpty, "\(locale.identifier):\n\(report.findings.joined(separator: "\n"))")
    }
}

/// The child side of `LocaleRenders`: its test runs only in the process `LocaleChild.run(_:into:)` started, and does
/// nothing in an ordinary run.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LocaleRendersChild {
    /// The states of set G, in the order the child renders them.
    static let states: [LocaleState] = [.s1, .s4, .settings, .signIn, .activitySheet]

    /// The words a German or Arabic table gives the rail's Home tile, which shows in S1 and S4; the report names them.
    static let homeKey = L10nKey.railHome

    /// Takes the locale, then renders S1 and S4 over the corpus, Settings on Messages & Media and the sign-in server
    /// step, light, into the folder the parent named; writes the report the parent reads (`LocaleRenderReport`).
    @Test(.enabled(if: LocaleChild.isChild))
    func childRendersItsLocale() async throws {
        // Arrange
        let locale = try #require(LocaleChild.locale)
        let direction = LocaleChild.take(locale)
        try #require(direction == locale.direction, "AppKit took its layout direction before the child set \(locale.identifier)")
        try #require(Locale.current.identifier == locale.identifier, "Foundation took its locale before the child set \(locale.identifier)")
        DesignScene.interfaceLocale = Locale(identifier: locale.identifier)
        let folder = try DesignRenders.folder(named: "locale-\(locale.rawValue)")

        // Act
        var renders: [LocaleRender] = []
        renders += try await Self.renderWindowStates(locale, into: folder)
        renders.append(try Self.renderSignIn(locale, into: folder))
        renders.append(try Self.renderActivitySheet(locale, into: folder))
        _ = try DesignAudits.write(renders.map(\.output), surface: "g-locale-\(locale.rawValue)", context: .other, into: folder)
        let words = try LocaleWords(locale)
        let found = renders.flatMap { render in render.findings.map { (render.state.name, $0) } }
        let gates = { (finding: TextFitFinding) in finding.blocksWhateverTheWords || words.concerns(finding) }
        let report = LocaleRenderReport(
            direction: direction == .rightToLeft ? "rightToLeft" : "leftToRight", untranslated: renders.flatMap(Self.untranslated),
            words: L10n.railHome(), renders: renders.map(\.state.name),
            findings: found.filter { gates($0.1) }.map { "\($0.0): \($0.1)" }
                + renders.flatMap { render in render.runTogether.map { "\(render.state.name): words run together in \($0.debugDescription)" } },
            others: found.filter { !gates($0.1) }.map { "\($0.0): \($0.1)" })
        try report.write(locale, in: folder.url)

        // Assert
        #expect(renders.count == Self.states.count)
    }

    /// S1 (Design Review at its newest message with a draft in the composer), S4 (the search field holding "glass" with
    /// the results card, the chosen result open with its flash) and Settings on Messages & Media at the Settings
    /// window's size, in one scene over the search renders' corpus, so the child builds one template.
    static func renderWindowStates(_ locale: RenderLocale, into folder: RenderRunFolder) async throws -> [LocaleRender] {
        let run = try await DesignScene.run(seeding: SearchRenders.parts) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            let review = try #require(manifest.rooms[.designReview])
            let window = try #require(scene.composition.window)
            var renders: [LocaleRender] = []
            try await ShellRenders.appear(.light, in: scene)
            await scene.show(review, in: session)
            try await scene.settle("design-review's message box") { window.pane.composer != nil }
            await ComposerRenders.type(locale.draft, in: scene, window: window)
            renders.append(try await render(.s1, locale, in: scene, window: try #require(scene.window), into: folder))

            await ComposerRenders.clear(in: scene, window: window)
            await scene.operate("scene.focusSearch") { window.perform(.search) }
            try await SearchRenders.type("glass", in: window, scene: scene)
            await scene.operate("scene.searchGlass") {
                window.searchField.escape()
                window.search?.search(for: "glass")
            }
            let results = try #require(window.search?.page)
            try await scene.settle("the glass results") { !results.cards.isEmpty }
            let first = try #require(results.cards.first?.result.record.event)
            await scene.operate("scene.chooseResult") { results.choose(first) }
            try await scene.settle("the chosen result's flash on its row") { SearchRenders.flashes(first, in: window.timeline) }
            // The sort link draws its own words directly, so the sidecar has no text runs for it.
            let sortKey = L10nKey.searchPageSortNewest
            let order = L10nResolver.main.render(sortKey, arguments: [])
            try #require(order != L10nResolver(translations: [:]).render(sortKey, arguments: []))
            try #require(results.sortButton.shownWords == order)
            try #require(!results.sortButton.isHiddenOrHasHiddenAncestor)
            renders.append(try await render(.s4, locale, in: scene, window: try #require(scene.window), into: folder))

            await SettingsRenders.answerAccountReads(of: session, in: scene)
            let settings = try await SettingsRenders.open(.messagesAndMedia, in: scene)
            renders.append(try await render(.settings, locale, in: scene, window: settings, into: folder))
            return renders
        }
        return run.value
    }

    /// The sign-in server step, the setup window's first page, at the main window's size.
    static func renderSignIn(_ locale: RenderLocale, into folder: RenderRunFolder) throws -> LocaleRender {
        RenderProcess.prepare()
        let controller = SetupWindowController(page: SetupPages.page(for: .askingServer(nil), context: SetupContext()), appIcon: SetupRenderPages.appIcon(dark: false), options: .fixed(.standard))
        let window = try #require(controller.window)
        let key = try LocaleState.signIn.key(locale)
        let output = try WindowRenderer.render(window, RenderRequest(key: key, set: .g), into: folder)
        let render = LocaleRender(state: .signIn, output: output, findings: TextFitAudit.findings(in: window), runTogether: [])
        window.close()
        return render
    }

    /// A conversation's Activity sheet (DESIGN 3.8.8.5) under a Settings that hides joins, pins always hidden: its longest
    /// pop-up item is the hidden kind's "Same as Settings", which must fit the 520 pt sheet in German.
    static func renderActivitySheet(_ locale: RenderLocale, into folder: RenderRunFolder) throws -> LocaleRender {
        RenderProcess.prepare()
        let choices = ConversationChoicesShown(settings: [.joinsAndLeaves: .hide], overrides: [.pins: .alwaysHide], origin: .readable)
        let model = ConversationActivityModel(choices: choices) { _ in }
        let window = FormsRenderFixtures.sheetWindow(FormHosting.activityLines(model) {})
        window.setContentSize(window.contentView?.fittingSize ?? .zero)
        let output = try WindowRenderer.render(window, RenderRequest(key: try LocaleState.activitySheet.key(locale), set: .g), into: folder)
        let render = LocaleRender(state: .activitySheet, output: output, findings: TextFitAudit.findings(in: window), runTogether: [])
        window.close()
        return render
    }

    /// Renders `window` as `state` in `locale` once the scene rests, with what `TextFitAudit` finds in it.
    static func render(
        _ state: LocaleState, _ locale: RenderLocale, in scene: DesignScene, window: NSWindow, into folder: RenderRunFolder
    ) async throws -> LocaleRender {
        let output = try await scene.render(RenderRequest(key: try state.key(locale), set: .g), of: window, into: folder)
        return LocaleRender(state: state, output: output, findings: TextFitAudit.findings(in: window), runTogether: runTogether(in: window))
    }

    /// The words of `render`'s state that its window does not draw in the process's language: each key of the state
    /// (`LocaleState.keys`) whose table gives no words other than the English base, or whose words the render's
    /// sidecar does not draw (its view runs, hosted SwiftUI's texts and placeholders, compared by letters).
    static func untranslated(_ render: LocaleRender) -> [String] {
        let english = L10nResolver(translations: [:])
        return render.state.keys.compactMap { key in
            let word = L10nResolver.main.render(key, arguments: [])
            if word == english.render(key, arguments: []) {
                return "\(render.state.name): \(key.rawValue) has no translation, \"\(word)\""
            }
            return RenderedText.contains(word, in: render.output.sidecar) ? nil : "\(render.state.name): \(key.rawValue) \"\(word)\" is not drawn"
        }
    }

    /// The system rows' sentences of `window` that name a person of the cast without the spaces of their name: a
    /// sentence keeps the words its template and its names hold, in either direction.
    static func runTogether(in window: NSWindow) -> [String] {
        TextFitAudit.rowSentences(in: window).filter { sentence in
            CorpusPerson.allCases.contains { person in
                let name = person.displayName
                return name.contains(" ") && !sentence.contains(name) && sentence.contains(name.replacingOccurrences(of: " ", with: ""))
            }
        }
    }
}

/// A state of set G.
enum LocaleState: String, Sendable, CaseIterable {
    /// S1: Design Review at its newest message, a draft in the composer.
    case s1
    /// S4: the search field holding "glass", the results card, the chosen result open with its flash.
    case s4
    /// Settings on Messages & Media.
    case settings
    /// The sign-in server step.
    case signIn
    /// A conversation's Activity sheet with a hidden kind's "Same as Settings".
    case activitySheet

    /// Keys of `Localization/en.strings` whose words the state draws: the rail, the header's tabs and the list in S1,
    /// the results card in S4, the window's frame, pane list and Messages & Media in Settings, and every word of the
    /// sign-in server step.
    var keys: [L10nKey] {
        switch self {
        // The header draws the tabs the window serves (Messages and Threads; Threads is the same word in German).
        case .s1: [.railHome, .railMentions, .listSectionDirectMessages, .headerTabMessages]
        case .s4: [.railHome, .headerTabMessages, .searchPageSortedBy]
        case .settings:
            [.settingsWindowTitle, .settingsAddAccount, .settingsPaneMessagesAndMedia, .settingsPanePrivacyAndSecurity, .settingsDownloadLabel, .settingsClearMediaCache]
        case .signIn: [.setupSignInTitle, .setupServerBody, .setupServerPlaceholder, .setupContinue]
        case .activitySheet: [.activitySheetTitle, .activityKindJoins, .activityKindUnsupported, .activityChoiceSameHidden, .activityChoiceAlwaysHide]
        }
    }

    /// The state's name in the report and the render's key.
    var name: String {
        switch self {
        case .s1: "s1"
        case .s4: "s4"
        case .settings: "settings-messages-and-media"
        case .signIn: "sign-in-server"
        case .activitySheet: "activity-sheet"
        }
    }

    /// The render's key in `locale`: the state's surface, the state named for set G, light, the window's size, the
    /// locale as the variant.
    @MainActor
    func key(_ locale: RenderLocale) throws -> RenderKey {
        switch self {
        case .s1, .s4: try RenderKey(surface: "s3", state: "locale-\(name)", appearance: .light, variant: locale.rawValue)
        case .settings: try RenderKey(surface: "s24", state: "locale-\(name)", appearance: .light, size: SettingsRenders.size, variant: locale.rawValue)
        case .signIn: try RenderKey(surface: "s22", state: "locale-\(name)", appearance: .light, variant: locale.rawValue)
        case .activitySheet: try RenderKey(surface: "s13", state: "locale-\(name)", appearance: .light, variant: locale.rawValue)
        }
    }
}

/// One render of set G with what `TextFitAudit` found in its window.
struct LocaleRender {
    /// The state.
    let state: LocaleState
    /// The render.
    let output: RenderOutput
    /// The texts that do not fit.
    let findings: [TextFitFinding]
    /// The system rows' sentences whose words ran together.
    let runTogether: [String]
}

/// What a locale child reports to its parent, as `<locale>-report.json` in the run folder.
struct LocaleRenderReport: Sendable, Equatable {
    /// The application's layout direction in the child: `leftToRight` or `rightToLeft`.
    let direction: String
    /// The words a state does not draw in the locale's language (`LocaleRendersChild.untranslated(_:)`), each prefixed
    /// with its state; empty when every state shows the table's words.
    let untranslated: [String]
    /// The rail's Home tile's words in the child.
    let words: String
    /// The states rendered.
    let renders: [String]
    /// What `TextFitAudit` found in the locale's own words (its table's strings and what its formatter wrote), any text
    /// it found unseen (drawn outside where its view shows, or squeezed to nothing) and any two texts drawn over each
    /// other, whatever their words, each prefixed with its state.
    let findings: [String]
    /// What it found cut or truncated in other text (names, addresses and messages, and words no table holds), which a
    /// long translation cannot have caused; for the critic, never gating here.
    let others: [String]

    /// Writes the report for `locale` into `folder`.
    func write(_ locale: RenderLocale, in folder: URL) throws {
        let value: JSONValue = [
            "direction": .string(direction), "untranslated": .array(untranslated.map(JSONValue.string)), "words": .string(words),
            "renders": .array(renders.map(JSONValue.string)), "findings": .array(findings.map(JSONValue.string)),
            "others": .array(others.map(JSONValue.string)),
        ]
        try Data(value.encoded()).write(to: Self.url(locale, in: folder))
    }

    /// Reads the report the child for `locale` wrote into `folder`.
    static func read(_ locale: RenderLocale, in folder: URL) throws -> LocaleRenderReport {
        let root = try JSONDocument.parse(Array(try Data(contentsOf: url(locale, in: folder)))).root
        return LocaleRenderReport(
            direction: try root.decode(String.self, at: "direction"), untranslated: try root.decode([String].self, at: "untranslated"),
            words: try root.decode(String.self, at: "words"), renders: try root.decode([String].self, at: "renders"),
            findings: try root.decode([String].self, at: "findings"), others: try root.decode([String].self, at: "others"))
    }

    /// Where the report of `locale` goes in `folder`.
    static func url(_ locale: RenderLocale, in folder: URL) -> URL {
        folder.appending(path: "\(locale.rawValue)-report.json", directoryHint: .notDirectory)
    }
}

/// The locale's own words, which a long translation can break: the strings of its table, each with its placeholders as
/// wildcards, and the texts its formatter wrote (date dividers, gutter times).
struct LocaleWords {
    /// One pattern per string of the table that holds at least three letters of its own.
    let patterns: [NSRegularExpression]

    /// The words of `locale`'s table, read from the child's bundle as `L10nResolver.main` reads it.
    init(_ locale: RenderLocale) throws {
        let url = try #require(Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: locale.table))
        let placeholder = try NSRegularExpression(pattern: #"%[0-9]+\$[@d]"#)
        patterns = try L10nTable.contents(of: url).values.compactMap { text in
            let literals = Self.literals(of: text, around: placeholder)
            guard literals.joined().filter(\.isLetter).count >= 3 else {
                return nil
            }
            return try NSRegularExpression(pattern: literals.map(NSRegularExpression.escapedPattern(for:)).joined(separator: ".+"))
        }
    }

    /// The literal parts of `text` between its placeholders.
    static func literals(of text: String, around placeholder: NSRegularExpression) -> [String] {
        let whole = text as NSString
        var parts: [String] = []
        var start = 0
        for match in placeholder.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            parts.append(whole.substring(with: NSRange(location: start, length: match.range.location - start)))
            start = match.range.location + match.range.length
        }
        parts.append(whole.substring(from: start))
        return parts
    }

    /// Whether `finding` is about the locale's own words: its text holds one of the table's strings, or the locale's
    /// formatter wrote it.
    func concerns(_ finding: TextFitFinding) -> Bool {
        finding.formatted || patterns.contains { $0.firstMatch(in: finding.text, range: NSRange(finding.text.startIndex..., in: finding.text)) != nil }
            || {
                if case .overlaps(let other) = finding.kind {
                    patterns.contains { $0.firstMatch(in: other, range: NSRange(other.startIndex..., in: other)) != nil }
                } else {
                    false
                }
            }()
    }
}

extension RenderLocale {
    /// The draft S1's composer holds, in the locale's language.
    var draft: String {
        switch self {
        case .german: "Ich lade die dunklen Aufnahmen nach dem Mittagessen hoch, dann gehen wir die Abstände im Kopfbereich gemeinsam durch"
        case .arabic: "سأرفع لقطات الوضع الداكن بعد الغداء، ثم نراجع المسافات في الترويسة معًا"
        }
    }
}
