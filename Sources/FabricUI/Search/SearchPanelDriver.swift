package import AppKit
internal import FabricComponents
package import FabricCore
package import FabricPresentation
package import FabricRichText
package import FabricSearch
internal import FabricStrings

/// The account-scoped inputs the suggestions panel reads.
package struct SearchPanelFeeds {
    /// The conversations and people.
    package var directory: (any SearchPanelDirectory)?
    /// Recent searches.
    package var recents: (any RecentSearchKeeping)?
    /// Whether "Remember recent searches" is on (V4; on by default).
    package var remembersSearches: () -> Bool = { true }
    /// Available query filters of the engine answering for this account.
    package var abilities: () async -> SearchAbilities = { [.from, .with] }
    /// The conversation the window shows, which In This Conversation and ⌥⌘F write.
    package var open: () -> SearchOpenConversation? = { nil }
    /// Names the account's rooms as they appear in the sidebar, when they are already visible there.
    package var conversation: (RoomId) -> SearchConversation? = { _ in nil }
    /// Resolves a typed name or address, using the same resolver as the results.
    package var resolveConversation: (String) async -> SearchConversation? = { _ in nil }
    /// An existing direct conversation for an exact local handle in the switcher.
    package var directConversation: (@Sendable (String) async -> SearchConversation?)?
    /// The account's recently opened conversations, newest first.
    package var recentRooms: () -> [RoomId] = { [] }
    /// Only a main conversation draft will be in the editor when a jump lands.
    package var hasDraft: (RoomId) -> Bool = { _ in false }
    package var startsMessage: (SearchConversation) -> Bool = { _ in false }
    /// A message begun after Return, interrupted before its local lookup finished.
    package var keepMessage: (RoomId?, UserText) -> Void = { _, _ in }
    /// The switcher can prepare the highlighted local conversation before Return confirms it.
    package var prepareJump: (RoomId) -> Void = { _ in }
    /// Now, which date values count from and R12 weighs openings at.
    package var now: () -> Date = { Date() }
    /// The calendar dates are read in.
    package var calendar = Calendar.autoupdatingCurrent

    func read(_ text: String, caret: Int) -> SearchTextReading {
        SearchTextReading(text: text, caret: caret, dates: QueryDateContext(now: now(), timeZone: calendar.timeZone))
    }

    /// No feeds.
    package init() {}
}

/// Drives the suggestions panel from the toolbar's field ([C63], 3.6.8.2): reads the text at the caret on each change, asks the
/// feeds for what that reading needs (the newest text's answers alone apply), shows the panel's content, moves the
/// selection for ↑ ↓ ← →, acts on Return, completes on Tab, and closes on Escape before the field clears.
@MainActor
package final class SearchPanelDriver {
    /// The panel.
    package let panel = SearchPanelView()
    /// The people listed for typed words, the shipped panel's source (the owner's report of 2026-11-18): the ones this
    /// Mac knows at once, the homeserver's after a pause in typing; the field sets it. Without it, the directory's alone.
    package var people: SearchPeopleLookup?
    /// The directory's people of the newest answer, in R12's order, before the lookup's are added.
    private var knownPeople: [SearchPerson] = []
    /// What it reads.
    package var feeds = SearchPanelFeeds() {
        didSet {
            tasks.cancelAll()
            askNumber &+= 1
            reversedMessages.removeAll()
            confirmJumpOnAnswer = nil
            confirmedConversation = nil
            searchAbilities = []
            inputs = SearchPanelInputs()
            knownPeople = []
            people?.clear()
            roomFacts = [:]
            requestedRooms = []
            namedRooms = [:]
            requestedNames = []
            resetConversationBadges()
        }
    }
    /// The field.
    private unowned let field: BandSearchField
    /// The visible field value and the selected IDs behind its displayed names.
    private var presentation = SearchConversationQuery("", conversation: { _ in nil })
    /// Photos for the conversation slots in the field's current projection.
    private let conversationPhotos = SearchConversationBadgePhotos()
    /// Names for rooms outside the current sidebar page, including rooms used in older searches.
    private var roomFacts: [RoomId: SearchConversation] = [:]
    /// Rooms already looked up for this account.
    private var requestedRooms: Set<RoomId> = []
    /// A unique conversation named by typed text or by an address.
    private var namedRooms: [String: SearchConversation] = [:]
    /// Names already looked up.
    private var requestedNames: Set<String> = []
    /// The page also draws the query, and refreshes when a previously unknown room is named.
    package var conversationNamesChanged: () -> Void = {}
    /// Tells the results page when the toolbar draft contains an unreadable date.
    package var unreadableDateDraftChanged: (Bool) -> Void = { _ in }
    /// What the panel shows for the newest text.
    package private(set) var reading = SearchTextReading.empty
    /// What the feeds answered for the newest text.
    package private(set) var inputs = SearchPanelInputs()
    /// Counts the asks: an answer of an older ask is dropped.
    private var askNumber: UInt64 = 0
    /// The last capability read for this account, refreshed when the panel opens.
    private var searchAbilities: SearchAbilities = []
    /// The last complete local answer. The people lookup can finish before or after it.
    private var answeredNumber: UInt64 = 0
    private var reversedMessages: [UInt64: UserText] = [:]
    private enum AfterJump {
        case compose, resumeDraft, find, runFind
        var finding: Bool { self == .find || self == .runFind }
    }
    private var afterJump: AfterJump = .compose
    private var pageMoves: [NSEvent.SpecialKey] = []
    /// A fast Return in the switcher belongs to this particular directory read. A later
    /// edit, dismissal or account change invalidates it through the same generation check.
    private var confirmJumpOnAnswer: UInt64? {
        didSet {
            if oldValue != confirmJumpOnAnswer {
                afterJump = .compose
                pageMoves.removeAll()
                field.editor.submittedLength = confirmJumpOnAnswer == nil ? nil : field.currentText.utf16.count
            }
        }
    }
    /// When a message was started before a jump resolved, the editor can hold
    /// the draft while the original local matches wait for an explicit choice.
    private(set) var choosingForDraft = false {
        didSet {
            field.draftGlyph = choosingForDraft ? IconOutline.draftPencil.image(side: 20) : nil
            field.setVoiceOverLabel(choosingForDraft ? L10n.draftsPageEditDraft() : L10n.toolbarSearch())
        }
    }
    /// Arrow presses on an incomplete jump list precede the same Return as the lookup.
    private var jumpOffset = 0
    /// The highlighted room in the last complete answer. A visible match that survives
    /// another letter should respond to Return even while that letter's read is in flight.
    private var confirmedConversation: RoomId?
    /// The off-main reads.
    private let tasks: ModelTasks
    /// Whether the panel was closed by Escape while the field kept its text.
    package private(set) var closedByEscape = false
    /// Repeating Find can reuse the cancelled words in the same conversation.
    /// The idle toolbar and a fresh search elsewhere must not show them.
    private var lastFind: String?
    /// The filter list opened explicitly by its keyboard command.
    private var showsShortcutFilters = false
    private(set) var showsQuickFilters = false

    func toggleQuickFilters() {
        guard !choosingForDraft else { return }
        confirmJumpOnAnswer = nil
        jumpOffset = 0
        showsQuickFilters.toggle()
        showsShortcutFilters = false
        show(selection: firstSelection)
        if showsQuickFilters { refreshAbilities() }
    }
    /// The switcher borrows the search editor. The submitted query can be several edits
    /// behind the field, and its room IDs need to survive their visible names.
    private struct InterruptedSearch {
        let query: String
        let shown: String
        let selection: NSRange?
        let history: UndoManager?
        let suggestions: Bool
    }
    private var interrupted: InterruptedSearch?
    package var jumpsToConversations: Bool { interrupted != nil }

    /// Return chose a conversation before its local directory read finished.
    /// Find must keep the editor even if the outgoing room has no commands yet.
    package var canFindAfterJump: Bool {
        jumpsToConversations && confirmJumpOnAnswer == askNumber && !field.editor.hasMarkedText()
            && (afterJump.finding || queryInField().text == reading.text)
    }

    package func findAfterJump() {
        afterJump = .find
        field.editor.submittedLength = nil
        field.editor.breakUndoCoalescing()
        field.editor.editingHistory?.removeAllActions()
        field.completion = ""
        showQuery("", caret: 0)
    }

    /// Repeating the shortcut starts another jump from the same search.
    package func beginJump() {
        guard !field.editor.hasMarkedText() else { return }
        if interrupted != nil { keepInterruptedMessage() }
        field.editor.breakUndoCoalescing()
        let origin = interrupted ?? InterruptedSearch(
            query: queryInField().text, shown: field.currentText, selection: field.currentEditor()?.selectedRange,
            history: field.editor.editingHistory, suggestions: !panel.isHidden)
        field.editor.editingHistory = TypingUndoManager()
        hide()
        people?.clear()
        resetConversationBadges()
        field.stringValue = ""
        interrupted = origin
    }

    /// A new search command takes over the text currently being typed.
    package func endJump() {
        keepInterruptedMessage()
        finishJump()
    }

    private func finishJump() {
        endDraftChoice()
        confirmJumpOnAnswer = nil
        interrupted = nil
    }

    private func endDraftChoice() {
        guard choosingForDraft else { return }
        field.editor.breakUndoCoalescing()
        field.editor.editingHistory?.removeAllActions()
        field.stringValue = ""
        choosingForDraft = false
    }

    /// The pending lookup can still identify the room of text entered after
    /// Return, but dismissal gives the keyboard back immediately.
    private func keepInterruptedMessage() {
        if choosingForDraft, !field.currentText.isEmpty {
            feeds.keepMessage(nil, UserText(field.currentText))
        } else if confirmJumpOnAnswer == askNumber, !afterJump.finding {
            let current = queryInField().text
            if current.hasPrefix(reading.text), current != reading.text {
                let words = UserText(String(current.dropFirst(reading.text.count)))
                if jumpOffset == 0 { reversedMessages[askNumber] = words }
                else { feeds.keepMessage(nil, words) }
            }
        }
    }

    /// The submitted query behind a temporary conversation switcher, including its active filters.
    package var resultsQuery: () -> String? = { nil }
    /// Takes the keyboard into the results for a preview. No match is opened by this step.
    package var enterResults: () -> Bool = { false }
    /// The selection the driver chose by itself for the current text, which an answer arriving later may still move to
    /// a matching conversation; nil once the keyboard moved it.
    private var automaticSelection: SearchPanelSelection?
    /// Whether "Message @user:server" is offered for a user.
    package var canMessage: (UserId) -> Bool = { _ in true }

    /// The panel's actions: a search runs, something opens, or the field's text changes.
    package var run: (String) -> Void = { _ in }
    /// A conversation opens with the words and any request to resume made after Return.
    package var openConversation: (SearchConversation, _ following: String, _ resumeDraft: Bool) -> Void = { _, _, _ in }
    package var openPage: (SearchPanelPage, [NSEvent.SpecialKey], _ following: String) -> Void = { _, _, _ in }
    /// An address opens.
    package var openAddress: (RoomAlias) -> Void = { _ in }
    /// A pasted link opens.
    package var openLink: (MatrixLink) -> Void = { _ in }
    /// A direct conversation with a user.
    package var message: (UserId) -> Void = { _ in }
    /// A person's profile opens.
    package var openProfile: (UserId) -> Void = { _ in }
    /// Return the keyboard to the view that the temporary switcher interrupted.
    var returnToCaller: () -> Void = {}
    /// The panel closed or showed: the host places it.
    var placed: () -> Void = {}

    /// Drives suggestions for `field`.
    init(field: BandSearchField, taskActivity: Activity) {
        self.field = field
        tasks = ModelTasks(taskActivity: taskActivity)
        conversationPhotos.changed = { [weak self] in self?.refreshConversationBadges() }
        panel.rowClicked = { [weak self] index in self?.act(onRow: index) }
        panel.resumeDraft = { [weak self] room in
            guard let self, !panel.isHidden, jumpsToConversations, !choosingForDraft, confirmJumpOnAnswer == nil,
                  !field.editor.hasMarkedText(), feeds.hasDraft(room.room), feeds.startsMessage(room) else { return }
            hide()
            openConversation(room, "", true)
        }
        panel.chipClicked = { [weak self] chip in self?.act(onChip: chip) }
        panel.removeRecent = { [weak self] query in self?.forget(query) }
        panel.clearRecents = { [weak self] in self?.forgetAll() }
        panel.selectionChanged = { [weak self] in self?.showCompletion() }
        panel.displayQuery = { [weak self] text in self?.display(text) ?? text }
        panel.queryConversation = { [weak self] text in
            let values = SearchFilterText(text).values(of: .in)
            return values.count == 1 ? self?.conversation(values[0]) : nil
        }
        field.queryBadges = { [weak self] text in self?.fieldBadges(for: text) ?? [:] }
    }

    /// Returns once every read the driver started has handed its answer back (tests).
    package func settled() async {
        await tasks.settled()
    }

    // MARK: Following the field

    /// The field took focus: the focused, empty panel (or the text's) shows and its feeds are asked.
    package func focused() {
        closedByEscape = false
        textChanged(selectFirst: queryInField().text.isEmpty)
        refreshAbilities()
    }

    private func refreshAbilities() {
        let abilities = feeds.abilities
        tasks.spawn { [weak self] in
            let supported = await abilities()
            guard let self, !Task.isCancelled, supported != self.searchAbilities else {
                return
            }
            self.searchAbilities = supported
            if !self.panel.isHidden {
                self.show()
            }
        }
    }

    /// On a results page the idle toolbar names the search displayed below it.
    package func unfocused() {
        dismissSuggestions()
    }

    /// Cancelling a jump hands the field back to the results below it. Selecting a destination or
    /// submitting a new search hides the suggestions directly and keeps the new destination instead.
    func dismissSuggestions() {
        let restore = interrupted
        if restore != nil { keepInterruptedMessage() }
        let submitted = panel.isHidden || field.editor.hasMarkedText() ? nil : resultsQuery()
        hide()
        if let query = restore?.query ?? submitted, restore != nil || queryInField().text != query {
            field.editor.breakUndoCoalescing()
            field.editor.editingHistory?.removeAllActions()
            showQuery(query)
        }
    }

    /// The text or the caret changed: the reading, the asks and the panel follow; the first row is selected when the
    /// text changed (3.6.8.2).
    package func textChanged(selectFirst: Bool = true, lookUpPeople: Bool = true) {
        // An empty draft is still a draft. Clearing it, or AppKit reporting
        // the initial empty editor, must not turn the next sentence into a search.
        guard !afterJump.finding, !choosingForDraft else { return }
        let read = queryInField()
        // Return already chose the query. While the local answer is in flight let the
        // field editor keep subsequent input, but never search the directory for it.
        if confirmJumpOnAnswer == askNumber, jumpsToConversations, !field.editor.hasMarkedText(),
            read.text.hasPrefix(reading.text), read.caret >= reading.text.utf16.count { return }
        confirmJumpOnAnswer = nil
        jumpOffset = 0
        showsShortcutFilters = false
        closedByEscape = false
        let text = read.text
        if !text.isEmpty { lastFind = nil }
        let updated = SearchConversationQuery(text, conversation: conversation, inlineIcons: true)
        if updated.shown != field.stringValue {
            showQuery(text, caret: read.caret)
        } else {
            let changed = updated.raw != presentation.raw
            followConversationBadges(updated)
            refreshConversationBadges()
            if changed {
                readConversations(in: [text])
            }
        }
        let previous = reading
        reading = feeds.read(text, caret: read.caret)
        if !reading.text.hasPrefix(previous.text) { confirmedConversation = nil }
        unreadableDateDraftChanged(!reading.unreadableDateRanges.isEmpty)
        if reading != previous {
            keepMatchingSuggestions(startingFromEmpty: previous.place == .nothing)
        }
        ask()
        if lookUpPeople { askPeople() }
        else { people?.clear() }
        if selectFirst {
            automaticSelection = firstSelection
        }
        show(selection: selectFirst ? firstSelection : nil)
    }

    /// Keeps known matches in place while the new text is being read and drops rows tied to the preceding read.
    private func keepMatchingSuggestions(startingFromEmpty: Bool) {
        inputs.valuePeople = []
        inputs.valueConversations = []
        let terms = reading.terms
        guard reading.isTypingTerms, !terms.isEmpty else {
            inputs.conversations = []
            inputs.people = []
            return
        }
        if startingFromEmpty || jumpsToConversations {
            if startingFromEmpty { inputs.conversations.removeAll(keepingCapacity: true) }
            // Backspacing or replacing the name can bring a recent room
            // straight back without waiting for another store read.
            var known = Set(inputs.conversations.map(\.conversation.room))
            for room in inputs.recentConversations where known.insert(room.room).inserted {
                inputs.conversations.append(SearchPanelConversation(room, alias: nil))
            }
            if let open = feeds.open()?.conversation, !inputs.conversations.contains(where: { $0.conversation.room == open.conversation.room }) {
                inputs.conversations.append(open)
            }
        }
        inputs.conversations = inputs.conversations.filter { candidate in
            terms.allSatisfy { SearchPanelRules.beginsAWord(of: candidate.conversation.name, with: $0) }
        }
        if jumpsToConversations {
            inputs.conversations = SearchNameOrder.ordered(inputs.conversations, query: reading.trimmed)
        }
        inputs.people = inputs.people.filter { person in
            terms.allSatisfy { SearchPanelRules.beginsAWord(of: person.name, with: $0) }
        }
    }

    /// Asks the people lookup for the typed words; any other reading lists no one from it.
    private func askPeople() {
        if reading.isTypingTerms {
            people?.ask(reading.terms.joined(separator: " "))
        } else {
            people?.clear()
        }
    }

    /// The lookup's people changed: the open panel draws them; a closed panel stays closed.
    package func peopleChanged() {
        guard !panel.isHidden, reading.isTypingTerms, answeredNumber == askNumber else {
            return
        }
        inputs.people = Self.merged(knownPeople, lookupPeople)
        show()
    }

    /// The lookup's published rows if they answer the panel's current terms.
    private var lookupPeople: [SearchPerson] {
        guard let people, people.answerText == reading.terms.joined(separator: " ") else {
            return []
        }
        return people.people
    }

    /// `known` in their order, each taking the lookup's picture when it has one, then the lookup's people not among them.
    static func merged(_ known: [SearchPerson], _ found: [SearchPerson]) -> [SearchPerson] {
        let pictures = Dictionary(found.map { ($0.user, $0.photo) }, uniquingKeysWith: { first, _ in first })
        let listed = known.map { SearchPerson(user: $0.user, name: $0.name, photo: $0.photo ?? pictures[$0.user] ?? nil) }
        let shown = Set(listed.map(\.user))
        return listed + found.filter { !shown.contains($0.user) }
    }

    /// The caret: the field editor's insertion point, else the text's end.
    private func caret(in text: String) -> Int {
        let length = (text as NSString).length
        guard let editor = field.currentEditor() as? NSTextView else {
            return length
        }
        return min(editor.selectedRange().location, length)
    }

    /// The selection a new text starts with: the first row, the focused, empty panel's too, as Slack's.
    private var firstSelection: SearchPanelSelection {
        .row(0)
    }

    /// Asks the feeds what the reading needs; only the newest ask's answers apply.
    private func ask() {
        askNumber &+= 1
        let number = askNumber
        let reading = reading
        let sources = SearchPanelAskSources(
            directory: feeds.directory, recents: feeds.recents, directConversation: jumpsToConversations ? feeds.directConversation : nil)
        let remembers = feeds.remembersSearches()
        let rooms = reading.place == .nothing ? Array(feeds.recentRooms().prefix(SearchPanelRules.recentConversationLimit)) : []
        if reading.place == .nothing {
            // Use the current account and sidebar, even on the very first open. The directory
            // still supplies the full records, including rooms outside the current list.
            if remembers, let cached = feeds.recents?.cachedRecents { inputs.recentSearches = cached }
            inputs.recentConversations = rooms.compactMap { feeds.conversation($0) }
        }
        tasks.spawn { [weak self] in
            let answer = await Self.answer(for: reading, feeds: sources, remembers: remembers, rooms: rooms)
            guard let self else { return }
            if let message = self.reversedMessages.removeValue(forKey: number) {
                let choices = answer.conversations.map(\.conversation)
                let exact = choices.filter { $0.name.localizedCaseInsensitiveCompare(reading.trimmed) == .orderedSame }
                let matches = choices.count == 1 ? choices : exact
                let destination = matches.count == 1 ? matches.first : nil
                let room = destination?.membership == .joined && destination?.mark != .space ? destination?.room : nil
                self.feeds.keepMessage(room, message)
                return
            }
            guard self.askNumber == number else { return }
            self.answered(answer)
        }
    }

    /// What the feeds answer for `reading`.
    @concurrent private nonisolated static func answer(
        for reading: SearchTextReading, feeds: SearchPanelAskSources, remembers: Bool, rooms: [RoomId]
    ) async -> SearchPanelAnswer {
        var answer = SearchPanelAnswer()
        let directory = feeds.directory
        if remembers, let recents = feeds.recents {
            answer.recentSearches = await recents.recent()
        }
        // Every answer reads the recent conversations, not only the empty field's, so clearing typed text shows them in
        // its first frame instead of an empty panel until the empty field's answer comes.
        switch reading.place {
        case .nothing:
            answer.recentConversations = await directory?.conversations(of: rooms) ?? []
        case .modifierValue(let modifier, let value, _):
            let typed = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
            switch modifier.values {
            case .people:
                let people = typed.isEmpty ? [] : await directory?.people(matching: typed) ?? []
                answer.valuePeople = SearchNameOrder.ordered(people, query: typed)
            case .conversations:
                let found = typed.isEmpty ? [] : await directory?.conversations(matching: typed) ?? []
                answer.valueConversations = SearchNameOrder.ordered(found, query: typed)
            case .dates, .fixed, .none:
                break
            }
        case .words, .modifierName:
            let terms = reading.terms.joined(separator: " ")
            guard !reading.hasConversationFilter, !terms.isEmpty else {
                break
            }
            if let direct = feeds.directConversation, terms == reading.trimmed, terms.hasPrefix("@"),
                terms != "@", !terms.contains(":"), !terms.contains(where: \.isWhitespace) {
                if let chat = await direct(terms) { answer.conversations = [SearchPanelConversation(chat, alias: nil)] }
            } else {
                let rooms = await directory?.conversations(matching: terms) ?? []
                answer.conversations = SearchNameOrder.ordered(rooms, query: terms)
            }
            let people = await directory?.people(matching: terms) ?? []
            answer.people = SearchNameOrder.ordered(people, query: terms)
        case .missing, .unreadableDate, .prefixTooShort:
            break
        }
        return answer
    }

    private func answered(_ answer: SearchPanelAnswer) {
        answeredNumber = askNumber
        // A typed query doesn't need another trip through recent-room storage on every letter.
        let recentRooms = reading.place == .nothing ? answer.recentConversations : inputs.recentConversations
        inputs = SearchPanelInputs(open: feeds.open())
        inputs.recentSearches = answer.recentSearches
        readConversations(in: answer.recentSearches)
        inputs.recentConversations = recentRooms
        inputs.conversations = answer.conversations
        knownPeople = answer.people
        if reading.isTypingTerms {
            inputs.people = Self.merged(knownPeople, lookupPeople)
        }
        inputs.valuePeople = answer.valuePeople
        inputs.valueConversations = answer.valueConversations
        show()
        if jumpOffset > 0, jumpsToConversations, automaticSelection == panel.selection, case .row(let first) = panel.selection {
            panel.select(.row(min(first + jumpOffset, panel.rowViews.count - 1)))
            automaticSelection = nil
        }
        jumpOffset = 0
        confirmedConversation = jumpsToConversations ? selectedCompletion?.room : nil
        if confirmJumpOnAnswer == answeredNumber {
            let next = afterJump
            let moves = pageMoves
            confirmJumpOnAnswer = nil
            guard jumpsToConversations, !panel.isHidden else { return }
            if next.finding {
                finishFindAfterJump(submit: next == .runFind)
                return
            }
            let current = queryInField().text
            let choseRow = moves.last == .carriageReturn
            if !moves.isEmpty, !field.editor.hasMarkedText(), current.hasPrefix(reading.text),
               current == reading.text || choseRow, case .page(let page) = selectedShortcutRow {
                let words = String(current.dropFirst(reading.text.count))
                hide()
                openPage(page, moves, words)
                return
            }
            if current == reading.text, next == .compose { confirm() }
            else if !finishTypingAhead(current, resumeDraft: next == .resumeDraft, choseRow: choseRow) { textChanged(lookUpPeople: false) }
        }
    }

    /// Keep search terms out of the message handoff, including on a miss.
    private func finishFindAfterJump(submit: Bool) {
        let words = field.currentText
        guard case .conversation(let chosen, _) = selectedShortcutRow, chosen.membership == .joined, chosen.mark != .space,
              !field.editor.hasMarkedText(), let window = ShellWindow.holding(field) else {
            endJump()
            textChanged(lookUpPeople: false)
            return
        }
        hide()
        openConversation(chosen, "", false)
        guard window.makeFirstResponder(field), let open = feeds.open(), open.conversation.conversation.room == chosen.room else { return }
        let query = open.clause + " " + words
        write(SearchFieldEdit(text: query, caret: query.utf16.count))
        if submit && !words.isEmpty { perform(.run(query)) }
    }

    /// Only a unique local match can receive a draft without another choice.
    /// The handoff itself never sends.
    private func finishTypingAhead(_ current: String, resumeDraft: Bool, choseRow: Bool) -> Bool {
        guard current.hasPrefix(reading.text), !field.editor.hasMarkedText(),
            case .conversation(let chosen, _) = selectedShortcutRow, chosen.membership == .joined, chosen.mark != .space
        else { return false }
        let text = String(current.dropFirst(reading.text.count))
        let position = caret(in: current) - reading.text.utf16.count
        if let choices = namesakes {
            chooseDestination(for: text, among: choices, selected: nil, caret: position)
            return true
        }
        let exact = inputs.conversations.map(\.conversation).filter { $0.name.localizedCaseInsensitiveCompare(reading.trimmed) == .orderedSame }
        // A room can outrank a provisional page of the same name. Don't
        // address the words meant for a list row to that room automatically.
        guard !choseRow, automaticSelection == nil || inputs.conversations.count == 1 || (exact.count == 1 && exact.first?.room == chosen.room) else {
            let matches = panel.content.rows.filter { row in
                guard case .conversation(let room, _) = row else { return false }
                return room.membership == .joined && room.mark != .space
            }
            chooseDestination(for: text, among: matches, selected: choseRow ? nil : chosen.room, caret: position)
            return true
        }
        hide()
        openConversation(chosen, text, resumeDraft)
        return true
    }

    /// Ranking is not a choice of recipient. Use the same name comparison
    /// that puts distinguishing addresses beside look-alike rows.
    private var namesakes: [SearchPanelRow]? {
        guard jumpsToConversations, automaticSelection == panel.selection, inputs.conversations.count > 1,
            case .conversation(let selected, let query) = selectedShortcutRow,
            selected.membership == .joined, selected.mark != .space else { return nil }
        let name = DisplayNames.key(selected.name)
        let matches = inputs.conversations.compactMap { item -> SearchPanelRow? in
            let room = item.conversation
            guard room.membership == .joined, room.mark != .space, DisplayNames.key(room.name) == name else { return nil }
            return .conversation(room, query: query)
        }
        return matches.count > 1 ? matches : nil
    }

    /// Freeze the local results while the same native editor accepts corrections
    /// to the message. No further searches or directory requests use those words.
    private func chooseDestination(for text: String, among matches: [SearchPanelRow], selected: RoomId?, caret: Int) {
        let index = matches.firstIndex { row in
            if case .conversation(let room, _) = row { room.room == selected } else { false }
        }
        choosingForDraft = true
        people?.clear()
        field.editor.breakUndoCoalescing()
        field.editor.editingHistory?.removeAllActions()
        field.stringValue = text
        let location = min(max(0, caret), text.utf16.count)
        (field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: location, length: 0))
        field.completion = ""
        let section = SearchPanelSection(header: .draftDestination, rows: matches)
        panel.show(SearchPanelContent(chips: [], sections: [section], footer: true), selection: index.map(SearchPanelSelection.row) ?? .none)
        refreshDrafts()
        placed()
    }

    /// Shows an explicit selection for a new query or preserves the chosen result when its matches change.
    private func show(selection: SearchPanelSelection? = nil) {
        guard !choosingForDraft, !closedByEscape else {
            return
        }
        inputs.open = feeds.open()
        inputs.supportsFrom = searchAbilities.contains(.from)
        inputs.supportsWith = searchAbilities.contains(.with)
        inputs.supportsMentions = searchAbilities.contains(.mentions)
        if !feeds.remembersSearches() {
            inputs.recentSearches = []
        }
        inputs.canMessage = canMessage
        inputs.now = feeds.now()
        inputs.calendar = feeds.calendar
        inputs.leadsWithConversation = jumpsToConversations
        inputs.matchingPage = jumpsToConversations ? SearchPanelPage.matching(reading.trimmed) : nil
        var content = showsShortcutFilters ? SearchPanelRules.filterList(inputs: inputs)
            : SearchPanelRules.content(reading: reading, inputs: inputs, label: panel.label)
        if showsQuickFilters {
            let chips = SearchQuickFilter.allCases.filter { available($0, open: inputs.open) }
            content = SearchPanelContent(chips: chips, sections: content.sections, footer: content.footer)
        }
        var kept = content == panel.content ? panel.selection : selection ?? panel.selection
        if selection == nil, automaticSelection == nil, case .row(let index) = kept,
            panel.content.rows.indices.contains(index), content != panel.content
        {
            let chosen = SearchPanelRowView.key(of: panel.content.rows[index])
            kept = content.rows.firstIndex { SearchPanelRowView.key(of: $0) == chosen }.map(SearchPanelSelection.row) ?? .none
        }
        if selection == nil, kept == .none, let automatic = automaticSelection {
            // The first row arrived after the text was read: it takes the selection the text began with.
            kept = automatic
        }
        if jumpsToConversations, let automatic = automaticSelection, kept == automatic,
            let jump = SearchPanelRules.firstConversation(in: content)
        {
            kept = .row(jump)
            automaticSelection = kept
        }
        panel.softSelection = !showsShortcutFilters
        panel.show(content, selection: kept)
        refreshDrafts()
        if let row = panel.chipRow {
            let text = SearchFilterText(reading.text)
            for view in row.chipViews {
                view.applied = view.chip.isApplied(to: text, open: inputs.open)
            }
        }
        placed()
    }

    /// Show that opening a result will resume writing before the user leaves
    /// the switcher. Never put the contents of a draft into a suggestion.
    package func refreshDrafts() {
        guard !panel.isHidden else { return }
        for view in panel.rowViews {
            switch view.row {
            case .conversation(let room, _), .recentConversation(let room):
                if room.membership == .joined, room.mark != .space, feeds.hasDraft(room.room) {
                    view.draft = jumpsToConversations && !choosingForDraft && feeds.startsMessage(room) ? .choice : .saved
                } else {
                    view.draft = .none
                }
            default: break
            }
        }
        showDraftHint()
        field.completion = completion() ?? ""
    }

    /// Rebuilds the visible actions after an account capability check finishes.
    func refreshAvailability() {
        show()
    }

    /// Closes the panel and invalidates any pending answer.
    package func hide() {
        showsQuickFilters = false
        showsShortcutFilters = false
        finishJump()
        confirmedConversation = nil
        jumpOffset = 0
        automaticSelection = nil
        askNumber &+= 1
        guard !panel.isHidden else {
            return
        }
        panel.show(.hidden, selection: .none)
        placed()
    }

    /// Clears the displayed data and reads belonging to the departing account.
    func forgetAccount() {
        resultsQuery = { nil }
        enterResults = { false }
        unreadableDateDraftChanged = { _ in }
        inputs = SearchPanelInputs()
        searchAbilities = []
        knownPeople = []
        hide()
        feeds = SearchPanelFeeds()
    }

    /// The row a search shortcut would act on.
    private var selectedShortcutRow: SearchPanelRow? {
        guard !panel.isHidden, case .row(let index) = panel.selection, panel.content.rows.indices.contains(index) else { return nil }
        return panel.content.rows[index]
    }

    /// The action of an enabled selected suggestion, excluding rows of unrelated kinds.
    private func selectedShortcutAction(_ shortcut: SearchFieldShortcut) -> SearchPanelAction? {
        guard let row = selectedShortcutRow else { return nil }
        let action = SearchPanelRules.action(of: row, reading: reading, now: feeds.now(), calendar: feeds.calendar)
        switch (shortcut, action) {
        case (.applySuggestion, .write): return action
        case (.openSuggestedConversation, .openConversation): return action
        case (.openSuggestedProfile, .openProfile): return action
        case (.openSuggestedAddress, .openAddress): return action
        case (.openSuggestedLink, .openLink): return action
        case (.messageSuggestedPerson, .message): return action
        default: return nil
        }
    }

    /// Whether a suggestion command is currently offered.
    func enablesShortcut(_ action: SearchFieldShortcut) -> Bool {
        switch action {
        case .submit:
            return panel.selection != .none || !queryInField().text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .clear:
            return !queryInField().text.isEmpty || !panel.isHidden
        case .dismiss, .next, .previous:
            return !panel.isHidden
        case .complete:
            guard case .row(let index) = panel.selection, panel.content.rows.indices.contains(index) else { return false }
            return SearchPanelRules.completes(panel.content.rows[index])
        case .clearRecents:
            return !panel.isHidden && panel.content.rows.contains {
                if case .recentSearch = $0 { return true }
                return false
            }
        case .removeRecent:
            if case .recentSearch? = selectedShortcutRow { return true }
            return false
        default:
            return selectedShortcutAction(action) != nil
        }
    }

    /// Runs the normal keyboard or suggestion action.
    func performShortcut(_ action: SearchFieldShortcut) {
        switch action {
        case .submit: confirm()
        case .dismiss: _ = escape()
        case .next: move(by: 1)
        case .previous: move(by: -1)
        case .complete: _ = complete()
        case .clearRecents: forgetAll()
        case .removeRecent:
            if case .recentSearch(let query)? = selectedShortcutRow { forget(query) }
        case .clear: break
        default:
            if let selected = selectedShortcutAction(action) { perform(selected) }
        }
    }

    // MARK: Keyboard

    /// A command of the field's editor; true when the panel took it.
    package func command(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            guard !panel.isHidden else { return enterResults() }
            move(by: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            guard !panel.isHidden else {
                return false
            }
            move(by: -1)
            return true
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:)):
            guard case .chip(let index) = panel.selection else {
                return selector == #selector(NSResponder.moveRight(_:)) && fillConversationName()
            }
            let step = selector == #selector(NSResponder.moveLeft(_:)) ? -1 : 1
            panel.select(.chip(min(max(index + step, 0), panel.content.chips.count - 1)))
            return true
        case #selector(NSResponder.insertNewline(_:)):
            confirm()
            return true
        case #selector(NSResponder.insertTab(_:)):
            return complete()
        default:
            return false
        }
    }

    /// ↑ ↓: from nothing to the chips or the first row; from the chips to the first row; between rows; ↑ from the
    /// first row to the chips.
    package func move(by step: Int) {
        // Return committed a destination. Wait for the local answer (a real room
        // still takes priority) without treating subsequent arrows as suggestions.
        if jumpsToConversations, confirmJumpOnAnswer == askNumber, afterJump == .compose,
           case .page = selectedShortcutRow, queryInField().text == reading.text, !field.editor.hasMarkedText() {
            pageMoves.append(step > 0 ? .downArrow : .upArrow)
            return
        }
        confirmJumpOnAnswer = nil
        panel.hover.pauseUntilPointerMoves()
        // A search action sits just below the provisional rooms. More rooms can
        // still arrive above that action. Keep arrows on visible rooms immediate.
        if awaitingJumpMatches, case .row(let index) = panel.selection,
            reading.trimmed == reading.terms.joined(separator: " "),
            jumpOffset > 0 || (step > 0 && index + step >= inputs.conversations.count) {
            jumpOffset = max(0, jumpOffset + step)
            return
        }
        let before = panel.selection
        defer {
            // A key pressed before any row arrived leaves the first row to take the selection when it does.
            if panel.selection != before {
                automaticSelection = nil
            }
        }
        let rows = panel.rowViews.count
        let chips = !panel.content.chips.isEmpty
        switch panel.selection {
        case .none:
            if step > 0 {
                panel.select(chips ? .chip(0) : rows > 0 ? .row(0) : .none)
            }
        case .chip:
            if step > 0, rows > 0 {
                panel.select(.row(0))
            }
        case .row(let index):
            let target = index + step
            if target < 0 {
                panel.select(chips ? .chip(0) : .row(0))
            } else if target < rows {
                panel.select(.row(target))
            }
        }
    }

    private var awaitingJumpMatches: Bool {
        if case .address = selectedShortcutRow { return false }
        return jumpsToConversations && reading.isTypingTerms && !reading.terms.isEmpty && answeredNumber != askNumber
            && !showsShortcutFilters && !showsQuickFilters && automaticSelection == panel.selection
            && (confirmedConversation == nil || selectedCompletion?.room != confirmedConversation)
    }

    /// Return: acts on the selection; with nothing selected and text typed, runs the search.
    package func confirm() {
        if afterJump.finding {
            afterJump = .runFind
            return
        }
        if choosingForDraft {
            if case .row(let index) = panel.selection { act(onRow: index) }
            return
        }
        // Return submits once. A second Return on the same query has the
        // same meaning as Down, including while the first matches are arriving.
        let text = queryInField().text
        if panel.isHidden, !field.editor.hasMarkedText(), text == resultsQuery(), enterResults() { return }
        if text != reading.text {
            // An Accessibility client (VoiceOver, a test runner) set the value without a text change reaching the field:
            // it is read now, as typing would have read it, so the confirm acts on the text the field holds.
            textChanged()
        }
        // Until the local matches arrive, the provisional first row may just say “Search”.
        // Explicit choices and regular message search still act immediately.
        if awaitingJumpMatches {
            // Return, arrows, Return can all arrive in the switcher. Only the
            // matching personal list can act on the last key, once it has rows.
            if confirmJumpOnAnswer == askNumber, !pageMoves.isEmpty, afterJump == .compose,
               case .page(let page) = selectedShortcutRow, page != .directories {
                pageMoves.append(.carriageReturn)
            }
            confirmJumpOnAnswer = askNumber
            return
        }
        if let choices = namesakes {
            chooseDestination(for: "", among: choices, selected: nil, caret: 0)
            return
        }
        switch panel.selection {
        case .row(let index):
            act(onRow: index)
        case .chip(let index):
            guard panel.content.chips.indices.contains(index) else { return }
            act(onChip: panel.content.chips[index])
        case .none:
            let text = reading.trimmed
            if !text.isEmpty {
                perform(.run(text))
            }
        }
    }

    /// Tab accepts the visible name suffix or completes a modifier, value or filter. Otherwise the
    /// key view loop moves on. Only Return opens a conversation.
    package func complete() -> Bool {
        // After Return the keyboard belongs to the incoming conversation.
        // Only a Tab before the first word asks to resume its saved draft.
        if jumpsToConversations, confirmJumpOnAnswer == askNumber, !afterJump.finding, !field.editor.hasMarkedText() {
            if queryInField().text == reading.text { afterJump = .resumeDraft }
            return true
        }
        if fillConversationName() { return true }
        guard !panel.isHidden, case .row(let index) = panel.selection, panel.content.rows.indices.contains(index) else {
            return false
        }
        let row = panel.content.rows[index]
        // An explicit selection wins. Otherwise Tab accepts the suggested
        // modifier while Return on the query continues to search the words.
        if case .modifierName = reading.place, panel.selection == automaticSelection,
            let completion = panel.content.rows.firstIndex(where: { if case .modifier = $0 { true } else { false } })
        {
            act(onRow: completion)
            return true
        }
        guard SearchPanelRules.completes(row) else {
            return false
        }
        act(onRow: index)
        return true
    }

    /// Escape cancels a replacement query but keeps a standalone global search. A temporary jump returns the keyboard
    /// and restores the query underneath it. False means the panel was already closed.
    package func escape() -> Bool {
        guard !panel.isHidden else {
            return false
        }
        // Find invoked over a conversation can return in one keystroke. A query
        // already on the results page and a filter picker each keep their own Escape.
        let finishFind = reading.hasConversationFilter && !showsQuickFilters && !showsShortcutFilters
            && resultsQuery() == nil && panel.content.rows.contains {
                switch $0 {
                case .query, .queryIn: true
                default: false
                }
            }
        let previous = interrupted
        dismissSuggestions()
        if let previous, let selection = previous.selection, field.currentEditor() === field.editor {
            // Undo positions belong to this exact rendering of the query. A renamed
            // room can change the positions even when the underlying filter is intact.
            if previous.shown == field.currentText, NSMaxRange(selection) <= previous.shown.utf16.count {
                field.editor.setSelectedRange(selection)
                field.editor.editingHistory = previous.history
            }
            if previous.suggestions { focused() }
            return true
        }
        closedByEscape = true
        if previous == nil, finishFind, !field.editor.hasMarkedText() {
            let query = queryInField().text
            field.editor.breakUndoCoalescing()
            field.editor.editingHistory?.removeAllActions()
            showQuery("")
            lastFind = query
        }
        if previous != nil || finishFind { returnToCaller() }
        return true
    }

    // MARK: Acting

    /// An explicit search from another field must not open a suggestion selected in this one.
    func submit(_ text: String) {
        perform(.run(text))
    }

    /// Acts on the selectable row at `index`.
    package func act(onRow index: Int) {
        let rows = panel.content.rows
        guard rows.indices.contains(index) else {
            return
        }
        perform(SearchPanelRules.action(of: rows[index], reading: reading, now: feeds.now(), calendar: feeds.calendar))
    }

    /// Whether the active suggestions field can apply this saved filter command.
    func canApplyShortcutFilter(_ filter: SearchQuickFilter) -> Bool {
        !choosingForDraft && !panel.isHidden && available(filter, open: feeds.open())
    }

    private func available(_ filter: SearchQuickFilter, open: SearchOpenConversation?) -> Bool {
        switch filter {
        case .inConversation: return open != nil
        case .fromMe: return searchAbilities.contains(.from)
        case .mentionsMe: return searchAbilities.contains(.mentions)
        case .hasLink, .inThread, .more: return true
        }
    }

    /// Runs the original filter action in the rebuilt search field.
    func applyShortcutFilter(_ filter: SearchQuickFilter) {
        guard canApplyShortcutFilter(filter) else { return }
        act(onChip: filter)
    }

    /// Applies the same quick filter from a chip, Return or a shortcut.
    package func act(onChip filter: SearchQuickFilter) {
        guard let action = SearchPanelRules.action(of: filter, reading: reading, open: feeds.open()) else { return }
        perform(action)
    }

    /// Scopes Find to the open conversation (⌥⌘F, Q14, S21). False when no conversation is open.
    @discardableResult
    package func writeOpenConversation() -> Bool {
        guard let open = feeds.open() else {
            return false
        }
        write(scope: open)
        return true
    }

    /// Replaces any earlier scope while keeping the other filters and words available for another search.
    package func write(scope conversation: SearchOpenConversation) {
        prepareFind(in: conversation)
    }

    /// Removes the conversation filter while keeping any other filters and the search words.
    package func removeConversationScope() {
        prepareFind(in: nil)
    }

    /// Repeating Find should let the next keystroke replace the previous search. Select the last
    /// uninterrupted group of words so that typing never overwrites an intervening filter.
    private func prepareFind(in conversation: SearchOpenConversation?) {
        guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        var query = queryInField().text
        if query.isEmpty, let conversation, let lastFind,
           SearchFilterText(lastFind).values(of: .in) == [conversation.conversation.written] {
            query = lastFind
        }
        let rest = SearchFilterText(query).removingAll(.in).text.trimmingCharacters(in: .whitespaces)
        let text = [conversation?.clause, rest].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        var words: Range<String.Index>?
        var groupStart: String.Index?
        for clause in SearchFilterText(text).clauses {
            switch clause.kind {
            case .filter: groupStart = nil
            case .words:
                let start = groupStart ?? clause.range.lowerBound
                groupStart = start
                words = start..<clause.range.upperBound
            }
        }
        guard let words else {
            let prefix = text.isEmpty ? "" : text + " "
            write(SearchFieldEdit(text: prefix, caret: prefix.utf16.count))
            return
        }
        let range = NSRange(words, in: text)
        write(SearchFieldEdit(text: text, caret: range.location))
        let start = presentation.shownCaret(range.location)
        let end = presentation.shownCaret(NSMaxRange(range))
        (field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: start, length: end - start))
    }

    /// Carries out `action`.
    private func perform(_ action: SearchPanelAction) {
        switch action {
        case .write(let edit):
            write(edit)
        case .showFilterList:
            showsShortcutFilters = true
            show(selection: .row(0))
        case .run(let text):
            if let date = feeds.read(text, caret: 0).unreadableDateRanges.first {
                write(SearchFieldEdit(text: text, caret: date.upperBound))
                return
            }
            showQuery(text)
            remember(text)
            hide()
            run(text)
        case .openConversation(let conversation):
            let draft = choosingForDraft ? field.currentText : ""
            hide()
            openConversation(conversation, draft, false)
        case .openPage(let page):
            hide()
            openPage(page, [], "")
        case .openAddress(let alias):
            hide()
            openAddress(alias)
        case .openLink(let link):
            hide()
            openLink(link)
        case .message(let user):
            hide()
            message(user)
        case .openProfile(let user):
            hide()
            openProfile(user)
        }
    }

    /// The field's text becomes `edit`, the caret placed, and the panel follows.
    package func write(_ edit: SearchFieldEdit) {
        showQuery(edit.text, caret: edit.caret)
        textChanged()
    }

    /// Puts a query in the field with selected conversation IDs projected to their visible names.
    package func showQuery(_ text: String, caret: Int? = nil) {
        if caret == nil { unreadableDateDraftChanged(false) }
        followConversationBadges(SearchConversationQuery(text, conversation: conversation, inlineIcons: true))
        field.stringValue = presentation.shown
        if let editor = field.currentEditor() as? NSTextView {
            let location = presentation.shownCaret(min(caret ?? (text as NSString).length, (text as NSString).length))
            editor.setSelectedRange(NSRange(location: location, length: 0))
        }
        readConversations(in: [text])
    }

    /// A cleared field or a changed account no longer owns the former conversation projection.
    func resetConversationBadges() {
        lastFind = nil
        unreadableDateDraftChanged(false)
        conversationPhotos.clear()
        presentation = SearchConversationQuery("", conversation: { _ in nil })
        refreshConversationBadges()
    }

    /// Binds the picture requests to the currently displayed tokens.
    private func followConversationBadges(_ updated: SearchConversationQuery) {
        presentation = updated
        conversationPhotos.follow(updated.badges, from: panel.avatars)
    }

    /// Updates inline images without changing text, selection or marked text.
    private func refreshConversationBadges() {
        field.refreshBadges()
    }

    /// Display name and mark for a selected room, whatever order names arrived in.
    package func conversation(_ value: String) -> SearchConversation? {
        guard let room = try? RoomId(value) else {
            guard let known = namedRooms[value] else { return nil }
            return feeds.conversation(known.room) ?? known
        }
        return feeds.conversation(room) ?? roomFacts[room]
    }

    /// The query's visible words, without a room ID even before it has been read.
    private func display(_ text: String) -> String {
        SearchConversationQuery(text, conversation: conversation).shown
    }

    /// The icons of the editor's actual text, never those of an earlier text at the same positions.
    private func fieldBadges(for text: String) -> [Int: NSImage] {
        guard presentation.shown == text else {
            return [:]
        }
        let font = field.font ?? BandSearchField.font
        var images: [Int: NSImage] = [:]
        for badge in presentation.badges {
            images[badge.index] = badge.image(
                font: font, ink: FabricColor.color(.searchTokenText), photo: conversationPhotos.image(for: badge.photo))
        }
        return images
    }

    private func showDraftHint() {
        if case .row(let index) = panel.selection, panel.rowViews.indices.contains(index), panel.rowViews[index].draft == .choice {
            panel.footer.instruction = L10n.searchHintResumeDraft()
        } else {
            panel.footer.instruction = nil
        }
    }

    /// Slack's completion after the caret while it ends the text: the rest of the selected conversation's name and
    /// "— Open" when the text begins that name, "— Search" on the query's row; nothing otherwise.
    private func showCompletion() {
        showDraftHint()
        if panel.selectedByPointer {
            automaticSelection = nil
            confirmJumpOnAnswer = nil
            jumpOffset = 0
        }
        field.completion = completion() ?? ""
        field.editorShowsPrefix = panel.isHidden
        guard jumpsToConversations else { return }
        switch selectedShortcutRow {
        case .conversation(let conversation, _), .recentConversation(let conversation):
            if conversation.mark != .space, conversation.membership == .joined { feeds.prepareJump(conversation.room) }
        default: break
        }
    }

    /// The completion `showCompletion` draws, if any.
    private func completion() -> String? {
        guard !panel.isHidden, case .row(let index) = panel.selection, panel.content.rows.indices.contains(index) else {
            return nil
        }
        let text = field.stringValue
        guard !text.isEmpty, caret(in: text) == (text as NSString).length else {
            return nil
        }
        switch panel.content.rows[index] {
        case .query: return awaitingJumpMatches ? nil : L10n.searchFieldCompletionSearch()
        case .page: return awaitingJumpMatches ? nil : L10n.searchFieldCompletion(rest: UserText(""))
        case .person: return L10n.searchFieldCompletionProfile()
        default: break
        }
        guard let match = selectedCompletion else { return nil }
        if namesakes != nil { return L10n.searchFieldChoose() }
        // The row labels its draft. Opening a direct conversation may
        // offer that draft beside a new answer instead of editing it.
        return L10n.searchFieldCompletion(rest: UserText(match.suffix))
    }

    /// The text after the matched prefix. Folding can change length (e.g. ß and ss), so take
    /// the suffix at the end of the match in the original name, not at the typed character count.
    private var selectedCompletion: (room: RoomId, suffix: String)? {
        guard !choosingForDraft, !panel.isHidden, case .row(let index) = panel.selection, panel.content.rows.indices.contains(index),
              case .conversation(let conversation, _) = panel.content.rows[index], conversation.hasKnownName,
              !field.stringValue.isEmpty
        else { return nil }
        if case .person(let user) = conversation.mark, SearchConversation.localPart(of: user.rawValue) == field.stringValue {
            return (conversation.room, "")
        }
        guard let prefix = conversation.name.range(of: field.stringValue, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) else { return nil }
        return (conversation.room, String(conversation.name[prefix.upperBound...]))
    }

    /// One Undo removes just the accepted suffix, even when the prefix was typed in this event.
    private func fillConversationName() -> Bool {
        guard let editor = field.currentEditor() as? NSTextView, !editor.hasMarkedText(),
              editor.selectedRange() == NSRange(location: editor.string.utf16.count, length: 0),
              editor.string == field.stringValue, let suffix = selectedCompletion?.suffix, !suffix.isEmpty else { return false }
        editor.breakUndoCoalescing()
        (editor.undoManager as? TypingUndoManager)?.finishTypingGroup()
        editor.insertText(suffix, replacementRange: editor.selectedRange())
        editor.breakUndoCoalescing()
        return true
    }

    /// The text and caret to send to the query parser.
    private func queryInField() -> (text: String, caret: Int) {
        let text = field.stringValue
        return presentation.edited(text, caret: caret(in: text))
    }

    /// Looks up only referenced rooms the sidebar does not already name.
    private func readConversations(in texts: [String]) {
        guard let directory = feeds.directory else {
            return
        }
        let values = texts.flatMap { SearchFilterText($0).clauses }.compactMap { clause -> String? in
            if case .filter(.in, let value) = clause.kind {
                return value
            }
            return nil
        }
        let rooms = values.compactMap { value -> RoomId? in
            guard let room = try? RoomId(value), feeds.conversation(room) == nil, requestedRooms.insert(room).inserted else { return nil }
            return room
        }
        let names = values.filter { !$0.hasPrefix("!") && requestedNames.insert($0).inserted }
        guard !rooms.isEmpty || !names.isEmpty else {
            return
        }
        let resolve = feeds.resolveConversation
        tasks.spawn { [weak self] in
            let found = await directory.conversations(of: rooms)
            var named: [String: SearchConversation] = [:]
            for name in names {
                named[name] = await resolve(name)
            }
            guard let self, !Task.isCancelled else {
                return
            }
            for room in found {
                self.roomFacts[room.room] = room
            }
            self.namedRooms.merge(named) { _, new in new }
            guard !self.choosingForDraft else { return }
            let query = self.queryInField()
            let updated = SearchConversationQuery(query.text, conversation: self.conversation, inlineIcons: true)
            if updated.shown != self.field.stringValue {
                self.showQuery(query.text, caret: query.caret)
            } else {
                self.followConversationBadges(updated)
                self.refreshConversationBadges()
            }
            self.panel.refreshQueryNames()
            self.conversationNamesChanged()
        }
    }

    /// Keeps `text` as the newest recent search, unless remembering is off.
    package func remember(_ text: String) {
        guard feeds.remembersSearches(), let recents = feeds.recents else {
            return
        }
        tasks.spawn {
            await recents.remember(text)
        }
    }

    /// Removes the recent search `query`, and the panel follows.
    private func forget(_ query: String) {
        guard let recents = feeds.recents else {
            return
        }
        askNumber &+= 1
        inputs.recentSearches.removeAll { $0 == query }
        show()
        tasks.spawn { [weak self] in
            await recents.forget(query)
            guard let self, !Task.isCancelled, !self.panel.isHidden else {
                return
            }
            self.ask()
        }
    }

    /// Clear: removes every recent search, and the panel follows.
    private func forgetAll() {
        guard let recents = feeds.recents else {
            return
        }
        askNumber &+= 1
        inputs.recentSearches = []
        show(selection: SearchPanelSelection.none)
        tasks.spawn { [weak self] in
            await recents.forgetAll()
            guard let self, !Task.isCancelled, !self.panel.isHidden else {
                return
            }
            self.ask()
        }
    }
}

/// The typing states that share the conversation and people feeds.
extension SearchTextReading {
    /// Whether the panel offers matching conversations and people for the field's terms.
    fileprivate var isTypingTerms: Bool {
        guard !hasConversationFilter else { return false }
        return switch place {
        case .words, .modifierName: true
        case .nothing, .modifierValue, .missing, .unreadableDate, .prefixTooShort: false
        }
    }
}

/// What the feeds answered for one reading.
private struct SearchPanelAnswer: Sendable {
    /// Recent searches.
    var recentSearches: [String] = []
    /// Recent conversations.
    var recentConversations: [SearchConversation] = []
    /// Conversations matching the terms.
    var conversations: [SearchPanelConversation] = []
    /// People matching the terms.
    var people: [SearchPerson] = []
    /// A modifier's people.
    var valuePeople: [SearchPerson] = []
    /// A modifier's conversations.
    var valueConversations: [SearchPanelConversation] = []
}

/// The feeds an ask reads off the main actor.
private struct SearchPanelAskSources: Sendable {
    /// The conversations and people.
    let directory: (any SearchPanelDirectory)?
    /// Recent searches.
    let recents: (any RecentSearchKeeping)?
    let directConversation: (@Sendable (String) async -> SearchConversation?)?
}

/// The extra configurable actions of the search field.
nonisolated enum SearchFieldShortcut: Equatable {
    /// Submit the query or chosen suggestion.
    case submit
    /// Clear the field and results.
    case clear
    /// Dismiss the suggestions, keeping the query.
    case dismiss
    /// Move to the next suggestion.
    case next
    /// Move to the previous suggestion.
    case previous
    /// Complete the selected filter or value.
    case complete
    /// Remove every recent search.
    case clearRecents
    /// Remove Selected Recent Search in the search field.
    case removeRecent
    /// Apply Selected Search Filter in the search field.
    case applySuggestion
    /// Open Suggested Conversation in the search field.
    case openSuggestedConversation
    /// Open Suggested Profile in the search field.
    case openSuggestedProfile
    /// Open Suggested Address in the search field.
    case openSuggestedAddress
    /// Open Suggested Matrix Link in the search field.
    case openSuggestedLink
    /// Message Suggested Person in the search field.
    case messageSuggestedPerson
}
