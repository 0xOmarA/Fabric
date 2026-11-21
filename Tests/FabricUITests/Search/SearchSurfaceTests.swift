import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
@testable import FabricSearch
import FabricUI
import Foundation
import Synchronization
import Testing

/// The search surfaces' AppKit parts (DESIGN.md 3.6, C63, C64): the toolbar field's scope, placeholder and typed rows,
/// the results card's controls, and a message card's chip, label and body.
@MainActor
struct SearchSurfaceTests {
    /// The room of the tests.
    static let room = try! RoomId("!design:example.org")

    /// A field in a window, with its controller.
    static func field() -> (SearchFieldController, NSWindow) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        window.contentView = host
        let field = BandSearchField()
        field.frame = NSRect(x: 200, y: 460, width: 325, height: 28)
        host.addSubview(field)
        let controller = SearchFieldController(field: field)
        controller.attach(to: window, host: host)
        return (controller, window)
    }

    /// Types `text` into the field as the field editor reports a change.
    static func type(_ text: String, into controller: SearchFieldController) {
        controller.field.stringValue = text
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: controller.field))
    }

    /// The band's field has one action target, installed by the window's search controller.
    @Test func searchFieldIsTheToolbarsCentredItem() {
        // Arrange
        let toolbar = MainToolbar()
        let previousTarget = toolbar.searchField.target
        let previousAction = toolbar.searchField.action

        // Act
        let controller = SearchFieldController(field: toolbar.searchField)

        // Assert
        #expect(toolbar.searchField === toolbar.band.searchField)
        #expect(controller.field === toolbar.searchField)
        #expect(previousTarget == nil)
        #expect(previousAction == nil)
        #expect(toolbar.searchField.target === controller)
        #expect(toolbar.searchField.delegate === controller)
    }

    /// The placeholder names the account's server, or its full user ID when another signed-in account shares the
    /// server.
    @Test func windowTitleAndSearchPlaceholderNameTheAccount() {
        // Arrange
        let (controller, window) = Self.field()

        // Act
        controller.name(server: "example.org", user: nil)
        let alone = controller.field.placeholderString
        controller.name(server: "example.org", user: "@noor:example.org")
        let shared = controller.field.placeholderString
        window.close()

        // Assert
        #expect(alone == "Search all of \u{2068}example.org\u{2069}")
        #expect(shared == "Search \u{2068}@noor:example.org\u{2069}")
    }

    /// The band field's clear cross and secondary ink are Slack's slightly translucent light ink on the aubergine field
    /// (white at 88 percent in light, the gallery's search), never solid #FFFFFF; dark keeps `railLabel`'s #FBEFFF at 90
    /// percent and Increase Contrast keeps the ink solid.
    @Test func bandFieldClearCrossUsesTranslucentInk() {
        // Arrange
        let field = BandSearchField()
        field.appearance = NSAppearance(named: .aqua)

        // Act
        let light = BandSearchField.secondaryInk(in: .light)
        let dark = BandSearchField.secondaryInk(in: .dark)
        let contrast = BandSearchField.secondaryInk(in: .highContrastLight)
        field.viewDidChangeEffectiveAppearance()

        // Assert
        #expect(abs(light.alphaComponent - 0.88) < 0.001, "\(light)")
        #expect(abs(dark.alphaComponent - 0.9) < 0.001, "\(dark)")
        #expect(contrast.alphaComponent == 1)
        #expect(field.clearInk.cgColor.components == light.cgColor.components)
    }

    /// Each keystroke asks for the conversations matching the text then in the field; an answer for older text is
    /// dropped, so the panel lists the newest text's matches only, after the query row.
    @Test func conversationSuggestionsFollowEachKeystroke() async {
        // Arrange
        let (controller, window) = Self.field()
        let describer = GatedDescriber()
        controller.driver.feeds.directory = describer
        let glass = SearchConversation(room: Self.room, name: "glass-experiments", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        let general = SearchConversation(
            room: try! RoomId("!general:example.org"), name: "general", mark: .publicRoom, line: .members(9), membership: .joined, encrypted: false)

        // Act
        Self.type("g", into: controller)
        Self.type("gl", into: controller)
        await describer.waitForAsked(2)
        await describer.answer("gl", with: [glass])
        await describer.answer("g", with: [general, glass])
        await controller.settled()
        let requests = controller.driver.asked
        let content = controller.driver.panel.content
        window.close()

        // Assert
        #expect(requests == ["g", "gl"])
        #expect(content.rows == [.query("gl"), .conversation(glass, query: "gl")])
    }

    /// C-190: incompatible targets disappear on editing, while matching history remains usable during the new read.
    @Test func editingSearchDropsOldTargetsAndKeepsMatchingRecents() async {
        // Arrange
        let (controller, window) = Self.field()
        let directory = GatedDescriber()
        controller.driver.feeds.directory = directory
        controller.driver.feeds.recents = InMemoryRecentSearches(["budget review", "glass plans"])
        let glass = SearchConversation(room: Self.room, name: "Glass", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        Self.type("g", into: controller)
        await directory.waitForAsked(1)
        await directory.answer("g", with: [glass])
        await controller.settled()
        let firstRows = controller.driver.panel.content.rows

        // Act
        Self.type("b", into: controller)
        let waitingRows = controller.driver.panel.content.rows
        await directory.waitForAsked(2)
        await directory.answer("b", with: [])
        await controller.settled()
        let answeredRows = controller.driver.panel.content.rows
        window.close()

        // Assert
        #expect(firstRows == [.query("g"), .conversation(glass, query: "g"), .recentSearch("glass plans")])
        #expect(waitingRows == [.query("b"), .recentSearch("budget review")])
        #expect(answeredRows == waitingRows)
    }

    /// The owner's report of 2026-11-18 ("the app seems to be full of these flickers"): typing letter by letter never
    /// shows the panel empty, between a letter and its answer the rows already listed stay (each keeps its view and its
    /// place), and when the answer comes a row whose content did not change is not configured again while the rows that
    /// go are removed. Fails if a letter drops the matches until its answer (the panel collapsed to its query row and
    /// grew again), if the panel makes its rows anew, or if it draws a row again that shows the same.
    @Test func typingLetterByLetterKeepsTheRowsThatStay() async {
        // Arrange
        let (controller, window) = Self.field()
        let describer = GatedDescriber()
        controller.driver.feeds.directory = describer
        func conversation(_ name: String) -> SearchConversation {
            SearchConversation(room: try! RoomId("!\(name):example.org"), name: name, mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        }
        let general = conversation("general")
        let glass = conversation("glass")
        let guide = conversation("guide")
        func seen() -> PanelFrame {
            PanelFrame(controller.driver.panel)
        }
        let glassKey = SearchPanelRowView.Key.conversation(glass.room)

        // Act
        Self.type("g", into: controller)
        await describer.waitForAsked(1)
        await describer.answer("g", with: [general, glass, guide])
        await controller.settled()
        let answeredG = seen()
        Self.type("gl", into: controller)
        let waitingGL = seen()
        await describer.waitForAsked(2)
        await describer.answer("gl", with: [glass])
        await controller.settled()
        let answeredGL = seen()
        Self.type("gl", into: controller)
        let sameText = seen()
        await describer.waitForAsked(3)
        await describer.answer("gl", with: [glass])
        await controller.settled()
        let answeredAgain = seen()
        window.close()

        // Assert
        let frames: [(String, PanelFrame)] = [("g answered", answeredG), ("gl waiting", waitingGL), ("gl answered", answeredGL), ("gl again", sameText), ("gl answered again", answeredAgain)]
        for (name, frame) in frames {
            #expect(!frame.hidden && !frame.rows.isEmpty, "the panel showed nothing at \(name)")
        }
        #expect(waitingGL.rows == answeredG.rows, "the rows listed went while gl's answer was on its way: \(waitingGL.rows)")
        for key in answeredG.rows {
            #expect(waitingGL.views[key] == answeredG.views[key] && waitingGL.tops[key] == answeredG.tops[key], "\(key) was made again or moved while gl's answer was on its way")
        }
        let expectedRows: [SearchPanelRowView.Key] = [.query, glassKey]
        #expect(answeredGL.rows == expectedRows)
        #expect(answeredGL.views[glassKey] == answeredG.views[glassKey], "glass, which stayed, got another view")
        #expect(answeredGL.configured[glassKey] == waitingGL.configured[glassKey], "glass, showing the same, was configured again when gl's answer came")
        #expect(answeredAgain.views == answeredGL.views && answeredAgain.configured == answeredGL.configured, "the same text and answer drew rows again")
    }

    /// The field asked the account's matches for "gl" when it forgets the account (the account left): the answer, which
    /// comes after, reaches neither the panel nor the field's next refresh, though the field still holds "gl".
    @Test func aMatchesReadHeldAcrossForgettingTheAccountShowsNothing() async {
        // Arrange
        let (controller, window) = Self.field()
        let describer = GatedDescriber()
        controller.driver.feeds.directory = describer
        let glass = SearchConversation(room: Self.room, name: "glass-experiments", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        Self.type("gl", into: controller)
        await describer.waitForAsked(1)

        // Act
        controller.forgetAccount()
        await describer.answer("gl", with: [glass])
        await controller.settled()
        let answered = controller.driver.panel.content
        Self.type("gl", into: controller)
        await controller.settled()
        let refreshed = controller.driver.panel.content
        window.close()

        // Assert
        #expect(answered == .hidden)
        #expect(refreshed.rows == [.query("gl")])
    }

    /// A reply to a typed query cannot reopen the panel after the field loses focus.
    @Test func anAnswerAfterFocusLeavesKeepsThePanelClosed() async {
        // Arrange
        let (controller, window) = Self.field()
        let directory = GatedDescriber()
        controller.driver.feeds.directory = directory
        window.makeFirstResponder(controller.field)
        controller.noteFocus()
        Self.type("gl", into: controller)
        await directory.waitForAsked(1)

        // Act
        window.makeFirstResponder(nil)
        controller.noteFocus()
        await directory.answer("gl", with: [])
        await controller.settled()
        let focused = controller.focused
        let panelHidden = controller.driver.panel.isHidden
        window.close()

        // Assert
        #expect(!focused)
        #expect(panelHidden)
    }

    /// The first account's recents are being read when the account leaves and the field is set up for the next account:
    /// the first account's answer, which comes after, is never kept, so the field focused again shows nothing until the
    /// next account's recents are read, and then lists them only. The field must hold focus first, or no recents would be
    /// asked for to wait on.
    @Test func aRecentsReadHeldAcrossTheNextAccountsSetupShowsOnlyTheNextAccounts() async throws {
        // Arrange
        let (controller, window) = Self.field()
        let first = GatedRecents()
        controller.driver.feeds.directory = first
        controller.driver.feeds.recentRooms = { [Self.room] }
        let glass = SearchConversation(room: Self.room, name: "glass-experiments", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        let general = SearchConversation(
            room: try! RoomId("!general:example.org"), name: "general", mark: .publicRoom, line: .members(9), membership: .joined, encrypted: false)
        window.makeFirstResponder(controller.field)
        controller.noteFocus()
        try #require(controller.focused)
        await first.waitForAsked(1)

        // Act
        controller.forgetAccount()
        controller.driver.feeds.directory = AnsweringRecents(recents: [general])
        controller.driver.feeds.recentRooms = { [general.room] }
        await first.answer(with: [glass])
        await controller.settled()
        window.makeFirstResponder(nil)
        window.makeFirstResponder(controller.field)
        controller.noteFocus()
        let onFocus = controller.driver.panel.content
        await controller.settled()
        let nextRecents = controller.driver.panel.content
        window.close()

        // Assert
        #expect(onFocus.rows.isEmpty)
        #expect(nextRecents.rows == [.recentConversation(general)])
    }

    /// ↓ moves the selection, Return acts on the selected row (a conversation opens and the field clears), Escape
    /// clears the field and reports it.
    @Test func arrowsReturnAndEscapeReachThePanelThroughTheField() async {
        // Arrange
        let (controller, window) = Self.field()
        let describer = GatedDescriber()
        controller.driver.feeds.directory = describer
        let glass = SearchConversation(room: Self.room, name: "glass-experiments", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        var opened: [RoomId] = []
        var escaped = 0
        controller.onOpenConversation = { opened.append($0) }
        controller.onEscape = { escaped += 1 }
        Self.type("gl", into: controller)
        await describer.waitForAsked(1)
        await describer.answer("gl", with: [glass])
        await controller.settled()
        let editor = NSTextView()

        // Act
        let first = controller.driver.panel.selection
        let moved = controller.control(controller.field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:)))
        let second = controller.driver.panel.selection
        _ = controller.control(controller.field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let afterReturn = controller.field.stringValue
        controller.driver.feeds.directory = nil
        Self.type("again", into: controller)
        _ = controller.control(controller.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        let firstEscape = (controller.field.stringValue, controller.driver.panel.content)
        _ = controller.control(controller.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        let afterEscape = (controller.field.stringValue, controller.driver.panel.content)
        await controller.settled()
        window.close()

        // Assert
        #expect(first == .row(0))
        #expect(moved)
        #expect(second == .row(1))
        #expect(opened == [Self.room])
        #expect(afterReturn == "")
        #expect(firstEscape.0 == "again" && firstEscape.1 == .hidden)
        #expect(afterEscape.0 == "")
        #expect(afterEscape.1 == .hidden)
        #expect(escaped == 1)
    }

    /// The views under `view` that VoiceOver reads as rows, in tree order.
    static func rows(under view: NSView) -> [NSView] {
        view.subviews.flatMap { subview in
            (subview.isAccessibilityElement() && subview.accessibilityRole() == .row ? [subview] : []) + rows(under: subview)
        }
    }

    /// Without the keyboard: an Accessibility press on the panel's "Search for" row submits the query, and a press on a
    /// conversation's row opens it, as a click does (VoiceOver, Voice Control, Switch Control).
    @Test func pressingASuggestionRowThroughAccessibilityActsOnIt() async throws {
        // Arrange
        let (controller, window) = Self.field()
        let describer = GatedDescriber()
        controller.driver.feeds.directory = describer
        let glass = SearchConversation(room: Self.room, name: "glass-experiments", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        var submitted: [String] = []
        var opened: [RoomId] = []
        controller.onSubmit = { text in submitted.append(text) }
        controller.onOpenConversation = { opened.append($0) }
        Self.type("gl", into: controller)
        await describer.waitForAsked(1)
        await describer.answer("gl", with: [glass])
        await controller.settled()
        let rows = Self.rows(under: controller.driver.panel)
        let labels = rows.map { $0.accessibilityLabel() ?? "" }
        let query = try #require(rows.first)
        let conversation = try #require(rows.first { $0.accessibilityLabel()?.contains("glass-experiments") == true })

        // Act
        let pressedQuery = query.accessibilityPerformPress()
        try #require(pressedQuery && submitted == ["gl"], "the query row's press submitted nothing: \(submitted)")
        Self.type("gl", into: controller)
        await describer.waitForAsked(2)
        await describer.answer("gl", with: [glass])
        await controller.settled()
        let again = try #require(Self.rows(under: controller.driver.panel).first { $0.accessibilityLabel()?.contains("glass-experiments") == true })
        let pressedConversation = again.accessibilityPerformPress()
        window.close()

        // Assert
        #expect(labels.count >= 2, "\(labels)")
        #expect(conversation !== query)
        #expect(pressedQuery && pressedConversation)
        #expect(submitted == ["gl"])
        #expect(opened == [Self.room])
    }

    /// The field's action, which an Accessibility confirm sends, submits a typed query as Return does; with the field
    /// empty (the clear button's action) it submits nothing; and the field sends it only for the whole string, never
    /// while typing pauses.
    @Test func confirmingTheFieldSubmitsATypedQuery() async throws {
        // Arrange
        let (controller, window) = Self.field()
        var submitted: [String] = []
        controller.onSubmit = { text in submitted.append(text) }
        let field = controller.field
        let action = try #require(field.action)

        // Act
        Self.type("budget", into: controller)
        let sent = field.sendAction(action, to: field.target)
        Self.type("", into: controller)
        _ = field.sendAction(action, to: field.target)
        window.close()

        // Assert
        #expect(sent)
        #expect(submitted == ["budget"])
        #expect(field.sendsWholeSearchString)
    }

    /// Selecting a visible result fills its row without painting the adjacent row.
    @Test(arguments: [DesignAppearance.light, .dark, .highContrastLight, .highContrastDark], [CGFloat(420), 720])
    func suggestedSelectionFillsOnlyTheSelectedRow(appearance: DesignAppearance, width: CGFloat) throws {
        // Arrange
        let panel = SearchPanelView()
        panel.appearance = NSAppearance(named: appearance.name)
        panel.frame = CGRect(x: 0, y: 0, width: width, height: 120)
        let content = SearchPanelContent(
            chips: [], sections: [SearchPanelSection(header: nil, rows: [.query("glass"), .recentSearch("budget")])], footer: false)

        // Act
        panel.show(content, selection: .row(0))
        panel.layoutSubtreeIfNeeded()
        let selected = try #require(panel.rowViews.first)
        let adjacent = try #require(panel.rowViews.last)

        // Assert
        let effective = DesignAppearance(selected.effectiveAppearance)
        let blue = FabricColor.resolved(.prefsNavSelected, in: effective).color.cgColor.components
        #expect(panel.rowViews.count == 2)
        #expect(selected.layer?.backgroundColor?.components == blue)
        #expect(adjacent.layer?.backgroundColor?.alpha == 0)
        #expect(selected.frame.height == 32)
        #expect(abs(selected.frame.width - width) <= 2)
    }

    /// The Add People directory shows its arc while the server answers.
    @Test func thePeopleDirectoryShowsAnArcWhileItSearches() {
        // Arrange
        let people = PeopleSuggestionsView()

        // Act
        people.show([], searching: "example.org")
        let spinner = people.searchSpinner

        // Assert
        #expect(spinner.map { $0.isDescendant(of: people) && !$0.isHidden } == true)
        #expect(Self.progressIndicators(in: people).isEmpty)
    }

    /// The system progress indicators under `view`.
    static func progressIndicators(in view: NSView) -> [NSProgressIndicator] {
        view.subviews.flatMap { sub in ((sub as? NSProgressIndicator).map { [$0] } ?? []) + progressIndicators(in: sub) }
    }

    /// The results card is half the content area, clamped to 400 to 600 pt (532 pt in a 1440 pt window's 1108 pt
    /// content area), beside a chosen result's conversation; as Slack's, the results fill the content area alone until a
    /// result is chosen, and below 980 pt a chosen result replaces the results.
    @Test func searchResultsAreMasterDetailAndNarrowWindowsStack() {
        // Arrange
        let content: CGFloat = 1_108

        // Act
        let standard = SearchLayout.cardWidth(contentArea: content)
        let narrow = SearchLayout.cardWidth(contentArea: 700)
        let wide = SearchLayout.cardWidth(contentArea: 2_000)

        // Assert
        #expect(standard == 532)
        #expect(narrow == 400)
        #expect(wide == 600)
        #expect(SearchLayout.arrangement(windowWidth: 1_440, chosen: true) == .beside)
        #expect(SearchLayout.arrangement(windowWidth: 1_440, chosen: false) == .resultsOnly)
        #expect(SearchLayout.arrangement(windowWidth: 980, chosen: false) == .resultsOnly)
        #expect(SearchLayout.arrangement(windowWidth: 960, chosen: false) == .resultsOnly)
        #expect(SearchLayout.arrangement(windowWidth: 960, chosen: true) == .conversationOnly)
    }

}

/// The suggestions panel as one frame shows it: whether it is hidden, its rows in order, and for each row its view, its
/// place and how many times it was configured.
@MainActor
struct PanelFrame {
    /// Whether the panel is hidden.
    let hidden: Bool
    /// The rows, in order, by what each is.
    let rows: [SearchPanelRowView.Key]
    /// Each row's view.
    let views: [SearchPanelRowView.Key: ObjectIdentifier]
    /// Each row's top.
    let tops: [SearchPanelRowView.Key: CGFloat]
    /// How many times each row's view was configured.
    let configured: [SearchPanelRowView.Key: Int]

    /// The frame `panel` shows now.
    init(_ panel: SearchPanelView) {
        let shown = panel.rowViews
        hidden = panel.isHidden
        rows = shown.map { SearchPanelRowView.key(of: $0.row) }
        var views: [SearchPanelRowView.Key: ObjectIdentifier] = [:]
        var tops: [SearchPanelRowView.Key: CGFloat] = [:]
        var configured: [SearchPanelRowView.Key: Int] = [:]
        for row in shown {
            let key = SearchPanelRowView.key(of: row.row)
            views[key] = ObjectIdentifier(row)
            tops[key] = row.frame.minY
            configured[key] = row.configurationCount
        }
        self.views = views
        self.tops = tops
        self.configured = configured
    }
}

/// A describer whose conversation answers the test releases one by one, in the order it chooses.
actor GatedDescriber: SearchPanelDirectory {
    /// The texts asked for and not answered, with their waits.
    private var waiting: [String: CheckedContinuation<[SearchConversation], Never>] = [:]
    /// How many texts were asked for.
    private var asked = 0
    /// Waits for a number of asks.
    private var askWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    /// Waits for the test's answer for `text`.
    func conversations(matching text: String) async -> [SearchPanelConversation] {
        let conversations: [SearchConversation] = await withCheckedContinuation { continuation in
            waiting[text] = continuation
            asked += 1
            let ready = askWaiters.filter { $0.0 <= asked }
            askWaiters.removeAll { $0.0 <= asked }
            ready.forEach { $0.1.resume() }
        }
        return conversations.map { SearchPanelConversation($0, alias: nil) }
    }

    /// No recents.
    func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        []
    }

    /// There are no people in this fixture.
    func people(matching text: String) async -> [SearchPerson] { [] }

    /// Returns once `count` texts were asked for.
    func waitForAsked(_ count: Int) async {
        guard asked < count else {
            return
        }
        await withCheckedContinuation { askWaiters.append((count, $0)) }
    }

    /// Answers `text` with `conversations`.
    func answer(_ text: String, with conversations: [SearchConversation]) {
        waiting.removeValue(forKey: text)?.resume(returning: conversations)
    }
}

/// A describer whose recents the test answers when it chooses, every ask so far at once (gaining focus may ask more than
/// once); it matches nothing.
actor GatedRecents: SearchPanelDirectory {
    /// The asks for the recents not answered yet.
    private var waiting: [CheckedContinuation<[SearchConversation], Never>] = []
    /// How many times the recents were asked for.
    private var asked = 0
    /// Waits for a number of asks.
    private var askWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    /// No matches.
    func conversations(matching text: String) async -> [SearchPanelConversation] {
        []
    }

    /// Waits for the test's answer, whatever cancels the asking task: a store read already running ends with its rows.
    func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        await withCheckedContinuation { continuation in
            waiting.append(continuation)
            asked += 1
            let ready = askWaiters.filter { $0.0 <= asked }
            askWaiters.removeAll { $0.0 <= asked }
            ready.forEach { $0.1.resume() }
        }
    }

    /// There are no people in this fixture.
    func people(matching text: String) async -> [SearchPerson] { [] }

    /// Returns once the recents were asked for `count` times.
    func waitForAsked(_ count: Int) async {
        guard asked < count else {
            return
        }
        await withCheckedContinuation { askWaiters.append((count, $0)) }
    }

    /// Answers every ask of the recents so far with `conversations`.
    func answer(with conversations: [SearchConversation]) {
        let answered = waiting
        waiting = []
        answered.forEach { $0.resume(returning: conversations) }
    }
}

/// A describer that answers the recents at once with `recents` and matches nothing.
struct AnsweringRecents: SearchPanelDirectory {
    /// The recents it answers.
    let recents: [SearchConversation]

    /// No matches.
    func conversations(matching text: String) async -> [SearchPanelConversation] {
        []
    }

    /// The recents.
    func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        recents
    }

    /// There are no people in this fixture.
    func people(matching text: String) async -> [SearchPerson] { [] }
}

/// The main-actor half of the per-keystroke conversation query's budget (3.6.2, BB 6.2): the field asks on each
/// keystroke from the main actor, and the describer's reads are `@concurrent`, so none of a read runs there.
@MainActor
struct SearchSuggestionIsolationTests {
    /// Three keystrokes ask three times, and every ask ran off the main thread.
    @Test func suggestionQueryDoesNoMainActorWork() async {
        // Arrange
        let (controller, window) = SearchSurfaceTests.field()
        let describer = ThreadRecordingDescriber()
        controller.driver.feeds.directory = describer

        // Act
        for text in ["g", "gl", "ga"] {
            SearchSurfaceTests.type(text, into: controller)
        }
        await controller.settled()
        let asks = describer.asks
        window.close()

        // Assert
        #expect(asks.count == 3)
        #expect(asks.allSatisfy { !$0 })
    }
}

/// A describer recording, for each conversation query, whether it ran on the main thread.
nonisolated final class ThreadRecordingDescriber: SearchPanelDirectory {
    /// For each ask, in order, whether it ran on the main thread.
    private let recorded = Mutex<[Bool]>([])

    /// The asks so far.
    var asks: [Bool] {
        recorded.withLock { $0 }
    }

    /// Records the thread, matches nothing.
    func conversations(matching text: String) async -> [SearchPanelConversation] {
        let main = Self.onMainThread()
        recorded.withLock { $0.append(main) }
        return []
    }

    /// No recents.
    func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        []
    }

    /// There are no people in this fixture.
    func people(matching text: String) async -> [SearchPerson] { [] }

    /// Whether the calling thread is the main thread (read in a synchronous function, where Foundation allows it).
    nonisolated static func onMainThread() -> Bool {
        Thread.isMainThread
    }
}
