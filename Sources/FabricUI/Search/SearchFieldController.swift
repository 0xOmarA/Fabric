package import AppKit
internal import FabricComponents
package import FabricCore
package import FabricPresentation
package import FabricRichText
internal import FabricSearch
internal import FabricStrings

/// Owns the toolbar's search field and suggestions (DESIGN.md §3.6.8.2).
///
/// The field keeps its native editor as the panel receives navigation and confirmation commands. Escape first
/// dismisses suggestions, then clears the query and restores the caller's previous content.
///
/// ```swift
/// let search = SearchFieldController(field: toolbar.searchField)
/// search.attach(to: window, host: window.contentView!)
/// search.onSubmit = { text in results.model.search(text) }
/// ```
package final class SearchFieldController: NSObject, NSSearchFieldDelegate {
    /// The field.
    package let field: BandSearchField
    /// The account's photo source, shared with the sidebar.
    package weak var avatars: (any RoomAvatarImages)? {
        didSet {
            driver.panel.avatars = avatars
            if oldValue !== avatars {
                driver.resetConversationBadges()
            }
        }
    }
    /// Drives the suggestions panel and the field's displayed query.
    package let driver: SearchPanelDriver
    /// The band that widens the field while it is the panel's first row.
    package weak var band: ToolbarBandView?
    /// The people listed for the field's text: the ones this Mac knows at once, the homeserver's after a pause in
    /// typing (the owner's report of 2026-11-18: people he never wrote to did not appear).
    package var people: SearchPeopleLookup? {
        didSet {
            wirePeople(replacing: oldValue)
        }
    }

    /// Detaches the previous lookup and follows the current account's people.
    private func wirePeople(replacing previous: SearchPeopleLookup?) {
        previous?.changed = {}
        driver.people = people
        people?.changed = { [weak driver] in
            driver?.peopleChanged()
        }
    }

    /// A person's profile was chosen in the panel.
    package var onOpenProfile: (UserId) -> Void = { _ in }
    /// The placeholder naming the account as Slack names its workspace: "Search example.org".
    package private(set) var basePlaceholder = ""
    /// Whether "Message @user:server" is offered for any user: the account can start a direct conversation (a guest
    /// cannot, DC 9.10).
    package var canMessage: (UserId) -> Bool = { _ in true }
    /// Whether the account has a direct conversation with a user, read off the main actor when `canMessage` refuses the
    /// user: a guest is offered "Message @user:server" only for a person it already has a direct conversation with
    /// (3.6.2, 3.13.3).
    package var directConversationExists: ((UserId) async -> Bool)?
    /// Return on the query row: search the query and its filters.
    package var onSubmit: (String) -> Void = { _ in }
    /// The field's text was edited, including when it already had the keyboard.
    package var onTextEdit: () -> Void = {}
    /// ↓ with no suggestions open: the shown results take the keyboard and choose their first result (B-126); false
    /// when no results are shown, and the field's editor moves the caret as usual.
    package var onDownToResults: () -> Bool = { false }
    /// A conversation suggestion was chosen.
    package var onOpenConversation: (SearchConversation, _ following: String, _ resumeDraft: Bool) -> Void = { _, _, _ in }
    package var onOpenPage: (SearchPanelPage, [NSEvent.SpecialKey]) -> Void = { _, _ in }
    /// "Open #room:server" was chosen.
    package var onOpenAddress: (RoomAlias) -> Void = { _ in }
    /// "Go to message" (or conversation, or profile) was chosen for a pasted link.
    package var onOpenLink: (MatrixLink) -> Void = { _ in }
    /// "Message @user:server" was chosen.
    package var onMessage: (UserId) -> Void = { _ in }
    /// Dismisses an open results facet before Escape reaches the field or its suggestions.
    package var dismissResultsFacet: () -> Bool = { false }
    /// Escape: the field is cleared; the results close.
    package var onEscape: () -> Void = {}
    /// Focus entered the field from this responder (nil when unknown), which Escape gives focus back to.
    package var focusEntered: (NSResponder?) -> Void = { _ in }
    /// Whether the field has focus.
    package private(set) var focused = false
    /// The responder that held focus before the field took it, which Escape gives focus back to (3.6.6).
    package private(set) weak var returnResponder: NSResponder? {
        didSet { returnSelection = nil }
    }
    private var returnSelection: NSRange?
    /// The answers of `directConversationExists`, by user.
    private var directAnswers: [UserId: Bool] = [:]
    /// The users whose direct conversation is being looked up.
    private var directAsked: Set<UserId> = []
    /// The view the panel sits in.
    private weak var host: NSView?
    private weak var window: NSWindow?
    /// Follows the window's first responder.
    private var responderObservation: NSKeyValueObservation?
    /// Resolver failures belong to the submitted expression, never to a newer draft.
    private var unresolvedQuery = ""
    private var unresolvedFilters: [SearchUnresolvedFilter] = []
    /// AppKit restarts the field editor while the band changes the field's style or size.
    private var placingPanel = false
    /// Follows the window's size, which the panel and the field's row are placed by again.
    private var resizeObservation: NotificationObservation?
    /// The off-main reads.
    private let tasks: ModelTasks
    /// Counts `forgetAccount()`: a read started before the latest one hands back nothing.
    private var generation: UInt64 = 0
    /// The app's one watcher of mouse-downs, installed exactly while the suggestions show (`watchClicksOutside(_:)`).
    private var outsideClicks: Any?

    /// Whether a mouse-down outside the field and the panel is being watched: exactly while the suggestions show.
    package var watchesClicksOutside: Bool {
        outsideClicks != nil
    }

    package init(field: BandSearchField, taskActivity: Activity = .current) {
        self.field = field
        tasks = ModelTasks(taskActivity: taskActivity)
        driver = SearchPanelDriver(field: field, taskActivity: taskActivity)
        super.init()
        field.delegate = self
        field.filters.target = self
        field.filters.action = #selector(toggleQuickFilters)
        field.tokenizer = { [weak self] text in
            guard self?.driver.choosingForDraft != true else { return [] }
            let clauses = SearchFilterText(text).clauses
            let dateNames = ["before", "after", "on", "during"]
            let includesDate = clauses.contains { clause in
                if case .filter(let modifier, _) = clause.kind { dateNames.contains(modifier.rawValue) } else { false }
            }
            let badDates = includesDate ? self?.driver.feeds.read(text, caret: 0).unreadableDateRanges ?? [] : []
            return clauses.compactMap { clause in
                guard case .filter(let modifier, let value) = clause.kind else {
                    return nil
                }
                let range = NSRange(clause.range, in: text)
                if let self, text == self.unresolvedQuery, self.unresolvedFilters.contains(where: {
                    $0.modifier == modifier && ($0.value == value || $0.value == "\"\(value)\"")
                }) {
                    return SearchFieldToken(range: range, kind: .notFound)
                }
                let kind: SearchFieldTokenKind
                switch modifier.rawValue {
                case "in": kind = .conversation
                case "from", "with", "mentions": kind = .person
                case "before", "after", "on", "during":
                    kind = badDates.contains(range.location..<NSMaxRange(range)) ? .notFound : .date
                default: kind = .other
                }
                return SearchFieldToken(range: range, kind: kind)
            }
        }
        field.editor.editingHistory = TypingUndoManager()
        wireDriver()
        // The controller answers the field's action itself. Return reaches it through `doCommand(by:)`; the action is
        // sent only for the whole string (never while typing pauses): by the clear button, with the field empty, and by
        // an Accessibility confirm (VoiceOver, Voice Control, any Accessibility client), which acts as Return does.
        field.sendsWholeSearchString = true
        field.target = self
        field.action = #selector(fieldAction(_:))
    }

    /// Places the panel over `host` and follows `window`'s focus: the field's focus shows the recents, its loss closes
    /// the panel and keeps the text.
    package func attach(to window: NSWindow, host: NSView) {
        self.host = host
        self.window = window
        resizeObservation = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: window, delivery: .duringPost) {
            [weak self] in
            self?.windowResized()
        }
        responderObservation = window.observe(\.firstResponder, options: [.old, .new]) { [weak self] window, change in
            let previous = change.oldValue.flatMap { $0 }
            MainActor.assumeIsolated {
                self?.firstResponderChanged(window.firstResponder, from: previous)
            }
        }
    }

    /// Registers the field's current suggestions and quick filters.
    package func installShortcuts(in dispatcher: ShortcutDispatcher) {
        let inField = { [weak self] in self?.focused == true && self?.field.isEnabled == true }
        for (command, action) in SearchCallFileShortcuts.searchFieldCommands {
            dispatcher.register(command, isInScope: inField, isEnabled: { [weak self] in self?.driver.enablesShortcut(action) == true },
                                perform: { [weak self] in
                if action == .clear { self?.escape() } else { self?.driver.performShortcut(action) }
            })
        }
        for (command, chip) in SearchCallFileShortcuts.searchChips {
            dispatcher.register(command, isInScope: inField,
                                isEnabled: { [weak self] in self?.driver.canApplyShortcutFilter(chip) == true },
                                perform: { [weak self] in self?.driver.applyShortcutFilter(chip) })
        }
    }

    /// Names the account in the placeholder: "Search example.org", or the full user ID when two signed-in
    /// accounts share the server.
    package func name(server: String, user: String?) {
        basePlaceholder = user.map { L10n.toolbarSearchPlaceholderUser(user: $0) } ?? L10n.toolbarSearchPlaceholder(server: server)
        if !driver.choosingForDraft, field.placeholderString != basePlaceholder { field.placeholderString = basePlaceholder }
    }

    /// A message has the keyboard immediately after Return in the switcher.
    package var writingAfterJump: Bool {
        guard let length = field.editor.submittedLength, window?.firstResponder === field.editor,
              !field.editor.hasMarkedText() else { return false }
        return field.editor.selectedRange().location >= length
    }

    package func insertJumpLine() {
        guard writingAfterJump else { return }
        // Search normalizes line breaks to spaces. Keep them in the message
        // that will be handed to the destination's composer.
        field.usesSingleLineMode = false
        field.editor.insertText("\n", replacementRange: field.editor.selectedRange())
        field.usesSingleLineMode = true
    }

    /// A new search started in the results list. Let the native field editor
    /// replace the previous query, including its filter tokens, in one edit.
    package func replaceQuery(startingWith event: NSEvent? = nil) {
        focusForFind()
        guard let editor = field.currentEditor(), editor === window?.firstResponder, !field.editor.hasMarkedText() else { return }
        editor.selectAll(nil)
        if let event { editor.keyDown(with: event) }
    }

    /// AppKit detaches its shared field editor as focus changes. Keep the
    /// control that owns the edit and its selection before opening the switcher.
    package func beginJump(takeFocus: () -> Void) {
        let editor = window?.firstResponder as? NSTextView
        let caller = editor?.isFieldEditor == true ? editor?.delegate as? NSTextField : nil
        let selection = editor?.selectedRange()
        driver.beginJump()
        if !focused { takeFocus() }
        noteFocus()
        if focused, let caller, caller !== field {
            returnResponder = caller
            returnSelection = selection
        }
    }

    /// Writes the open conversation into the query and focuses the field.
    package func findInConversation() {
        focusForFind()
        driver.writeOpenConversation()
    }

    /// Writes `conversation` into the query and focuses the field, as ⌘F does for the open one.
    package func find(in conversation: SearchOpenConversation) {
        focusForFind()
        driver.write(scope: conversation)
    }

    /// Returning focus to the field ends its previous edit. Leave jump mode first so that
    /// ending the edit does not discard the words just typed in the switcher.
    private func focusForFind() {
        driver.endJump()
        window?.makeFirstResponder(field)
        noteFocus()
    }

    /// Reads whether the field has focus now: a command that focused it calls this, as the window's own focus changes
    /// do.
    package func noteFocus(from previous: NSResponder? = nil) {
        let alreadyFocused = focused
        firstResponderChanged(window?.firstResponder, from: previous)
        if alreadyFocused, focused, driver.panel.isHidden {
            driver.focused()
        }
    }

    /// Cancels the account's search work and releases its sources, actions and presentation.
    package func forgetAccount() {
        tasks.cancelAll()
        generation &+= 1
        canMessage = { _ in false }
        directConversationExists = nil
        onSubmit = { _ in }
        onTextEdit = {}
        onDownToResults = { false }
        onOpenConversation = { _, _, _ in }
        onOpenPage = { _, _ in }
        onOpenAddress = { _ in }
        onOpenLink = { _ in }
        onMessage = { _ in }
        onOpenProfile = { _ in }
        driver.forgetAccount()
        showUnresolved([], in: "")
        people?.clear()
        people = nil
        directAnswers = [:]
        directAsked = []
        returnResponder = nil
        avatars = nil
        basePlaceholder = ""
        field.placeholderString = basePlaceholder
    }

    /// Whether the idle field reads "Search: " before the query, as Slack's does while its results page shows.
    package func showsResultsPrefix(_ shown: Bool) {
        field.idlePrefix = shown ? L10n.toolbarSearchResultsPrefix() : ""
    }

    /// Transfer a failed sidebar lookup to the editable toolbar, just as if submitted from there.
    package func submitFromSidebar(_ text: String) {
        focusForFind()
        driver.submit(text)
    }

    /// Shows the query in the field with the caret at the end.
    package func show(text: String) {
        driver.showQuery(text)
    }

    /// Draws the submitted expression's unresolved clauses without touching its text, selection or undo history.
    package func showUnresolved(_ filters: [SearchUnresolvedFilter], in query: String) {
        guard query != unresolvedQuery || filters != unresolvedFilters else { return }
        unresolvedQuery = query
        unresolvedFilters = filters
        field.refreshTokens()
    }

    /// Another destination won while the field had the keyboard and its suggestions were open, unsubmitted: the
    /// keyboard leaves the field, which closes the panel as any focus change does, and the typed text stays (C-366).
    package func giveWay() {
        // Only open suggestions give way: with a submitted search the panel is closed and the field keeps the keyboard,
        // so Escape there still leaves the results (A122).
        guard focused, !driver.panel.isHidden, let window, isField(window.firstResponder) else {
            return
        }
        window.makeFirstResponder(nil)
    }

    /// Clears the query and closes the panel.
    package func clear() {
        showUnresolved([], in: "")
        people?.clear()
        driver.resetConversationBadges()
        field.editor.editingHistory?.removeAllActions()
        field.stringValue = ""
        driver.hide()
    }

    /// Updates visible suggestions after an action's availability changes.
    private func refresh() {
        guard focused, !driver.panel.isHidden else {
            return
        }
        driver.refreshAvailability()
    }

    /// Whether "Message `user`" is offered now: always when the account can start a direct conversation, else only once
    /// the lookup found one with them (asked here the first time).
    private func offersMessage(to user: UserId) -> Bool {
        if canMessage(user) {
            return true
        }
        guard let directConversationExists else {
            return false
        }
        if let answer = directAnswers[user] {
            return answer
        }
        if directAsked.insert(user).inserted {
            let asked = generation
            tasks.spawn { [weak self] in
                let exists = await directConversationExists(user)
                guard let self, self.generation == asked else {
                    return
                }
                self.directAnswered(exists, for: user)
            }
        }
        return false
    }

    /// Takes whether the account has a direct conversation with `user`.
    private func directAnswered(_ exists: Bool, for user: UserId) {
        directAsked.remove(user)
        directAnswers[user] = exists
        refresh()
    }

    // MARK: NSSearchFieldDelegate

    /// Reads the edited value and updates suggestions.
    package func controlTextDidChange(_ obj: Notification) {
        focused = true
        onTextEdit()
        driver.textChanged()
    }

    /// Routes commands from the native field editor to the panel while the editor retains focus.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if !dismissResultsFacet(), !driver.escape() {
                finishEscape()
            }
            return true
        }
        if driver.command(commandSelector) {
            return true
        }
        return commandSelector == #selector(NSResponder.moveDown(_:)) && driver.panel.isHidden && onDownToResults()
    }

    /// The field's action: an Accessibility confirm acts as Return does (a query typed is submitted, or the row the
    /// arrows chose is acted on); the clear button sends it with the field empty, which the text change already
    /// handled, so an empty field does nothing.
    @objc private func fieldAction(_ sender: NSSearchField) {
        guard !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        driver.confirm()
    }

    /// Returns once the field's reads and the panel's reads have finished.
    package func settled() async {
        await tasks.settled()
        await driver.settled()
    }

    /// Gives an open facet first refusal before dismissing the search itself.
    package func escape() {
        if !dismissResultsFacet() { finishEscape() }
    }

    /// Clears the field and gives focus back to the window's search destination.
    private func finishEscape() {
        clear()
        onEscape()
    }

    /// The first responder changed from `previous`: the field's focus shows the recents and remembers where focus was;
    /// any other responder closes the panel.
    private func firstResponderChanged(_ responder: NSResponder?, from previous: NSResponder?) {
        guard !placingPanel else {
            return
        }
        let now = isField(responder)
        guard now != focused else {
            return
        }
        focused = now
        if now {
            // Dismissing Sort or a result's More menu returns to the submitted query.
            // Reopening suggestions here would cover the results the user was just reading.
            if MenuCard.restoringFocus === field { return }
            if let previous, !isField(previous) {
                returnResponder = previous
                focusEntered(previous)
            }
            driver.focused()
        } else {
            driver.unfocused()
        }
    }

    /// Whether `responder` is the field or its field editor.
    private func isField(_ responder: NSResponder?) -> Bool {
        guard let responder else {
            return false
        }
        return responder === field || responder === field.editor
            || (responder as? NSTextView)?.delegate === field
    }

    /// Whether `panel` already stands over everything else of `host`: last in `host`, or last among the views a page
    /// covering `host` keeps waiting under it (`FieldCover`'s hidden holder, a view of `host`), where it is back on top
    /// when the page goes. Adding it again then would only move it out from under the page and back on every refresh.
    package static func standsFrontmost(_ panel: NSView, in host: NSView) -> Bool {
        host.subviews.last === panel || host.subviews.contains { $0.isHidden && $0.subviews.last === panel }
    }

    /// Connects the panel's actions to the field's, and places it under the field when it shows.
    private func wireDriver() {
        driver.returnToCaller = { [weak self] in self?.returnKeyboard() }
        driver.canMessage = { [weak self] user in
            self?.offersMessage(to: user) ?? false
        }
        driver.placed = { [weak self] in
            self?.placeDriverPanel()
        }
        driver.run = { [weak self] text in
            self?.onSubmit(text)
        }
        driver.openConversation = { [weak self] conversation, following, resumeDraft in
            self?.clear()
            self?.onOpenConversation(conversation, following, resumeDraft)
        }
        driver.openAddress = { [weak self] alias in
            self?.clear()
            self?.onOpenAddress(alias)
        }
        driver.openPage = { [weak self] page, moves in
            self?.clear()
            self?.onOpenPage(page, moves)
        }
        driver.openLink = { [weak self] link in
            self?.clear()
            self?.onOpenLink(link)
        }
        driver.message = { [weak self] user in
            self?.clear()
            self?.onMessage(user)
        }
        driver.openProfile = { [weak self] user in
            self?.onOpenProfile(user)
        }
    }

    /// Installs or removes the one watcher of the app's mouse-downs: while the suggestions show, a mouse-down anywhere
    /// outside the field and the panel, in this window or another of the app's, closes them (`pointerWentDown(_:)`), and
    /// the event goes on to what it landed on, so the same click opens the row, places the caret or presses the button.
    private func watchClicksOutside(_ watching: Bool) {
        if watching, outsideClicks == nil {
            outsideClicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    self?.pointerWentDown(event)
                }
                return event
            }
        } else if !watching, let monitor = outsideClicks {
            NSEvent.removeMonitor(monitor)
            outsideClicks = nil
        }
    }

    /// A mouse-down reached the app while the suggestions show. One outside the field and the panel closes them as
    /// Slack's do, in one frame: the typed text stays, nothing is searched, and the keyboard goes back to where it was
    /// before the field took it, from where a view the click lands on that takes the keyboard takes it (the owner's
    /// report of 2026-11-24: only the few views that take the keyboard closed them). A mouse-down in the field or the
    /// panel changes nothing.
    package func pointerWentDown(_ event: NSEvent) {
        guard !driver.panel.isHidden, let window else {
            return
        }
        if event.windowNumber == window.windowNumber, Self.lands(event, in: field) || Self.lands(event, in: driver.panel) {
            return
        }
        returnKeyboard()
        driver.dismissSuggestions()
    }

    /// Restore the exact editor (including a thread reply) if it still belongs to this window.
    private func returnKeyboard() {
        guard let window, isField(window.firstResponder) else { return }
        if let back = returnResponder as? NSView, let content = window.contentView,
            back.isDescendant(of: content), !back.isHiddenOrHasHiddenAncestor, window.makeFirstResponder(back)
        {
            if let range = returnSelection, let editor = (back as? NSTextField)?.currentEditor() as? NSTextView,
               window.firstResponder === editor, NSMaxRange(range) <= editor.string.utf16.count {
                editor.setSelectedRange(range)
            }
            return
        }
        window.makeFirstResponder(nil)
    }

    /// Whether `event`, a mouse-down in the window holding `view`, landed inside `view`.
    private static func lands(_ event: NSEvent, in view: NSView) -> Bool {
        !view.isHiddenOrHasHiddenAncestor && view.bounds.contains(view.convert(event.locationInWindow, from: nil))
    }

    @objc private func toggleQuickFilters() {
        driver.toggleQuickFilters()
    }

    /// Places the panel around the toolbar field while the native text editor remains in the band.
    /// Closing the panel restores the band's idle field width.
    private func placeDriverPanel() {
        // Replacing the placeholder of an empty search field restarts AppKit
        // editing. That temporary focus change belongs to this same panel.
        placingPanel = true
        defer { placingPanel = false }
        let placeholder = driver.choosingForDraft ? L10n.searchJumpMessage() : basePlaceholder
        if field.placeholderString != placeholder { field.placeholderString = placeholder }
        field.filters.isHidden = driver.panel.isHidden || driver.choosingForDraft
        field.filters.isOn = driver.showsQuickFilters
        field.filters.setAccessibilityExpanded(driver.showsQuickFilters)
        watchClicksOutside(!driver.panel.isHidden)
        let panel = driver.panel
        guard !panel.isHidden, let host else {
            band?.expandedSearchPlace = nil
            if field.drawsAsPanelRow {
                field.drawsAsPanelRow = false
            }
            return
        }
        // The panel hangs centred from the field's resting place, as Slack's does from its title-bar field.
        band?.layoutSubtreeIfNeeded()
        let resting: CGRect
        if let band, let frame = band.restingSearchFrame {
            resting = band.convert(frame, to: host)
        } else {
            resting = field.convert(field.bounds, to: host)
        }
        let inset = SearchPanelMetrics.fieldInset
        let boundary = host.bounds.insetBy(dx: SearchPanelMetrics.windowInset, dy: 0)
        var width = min(panel.neededWidth, boundary.width)
        var x = min(max(resting.midX - width / 2, boundary.minX), boundary.maxX - width)
        if let band {
            // Never over back, forward or Help: the panel keeps a gap to the band's controls on either side (the owner's
            // report of 2026-11-23).
            let span = band.clearSpan
            let lower = band.convert(CGPoint(x: span.lowerBound, y: 0), to: host).x + SearchPanelMetrics.controlGap
            let upper = band.convert(CGPoint(x: span.upperBound, y: 0), to: host).x - SearchPanelMetrics.controlGap
            let (low, high) = lower <= upper ? (lower, upper) : (upper, lower)
            // It slides along before it narrows, so it keeps Slack's width wherever the window has room.
            x = max(min(x, high - width), low)
            width = max(min(width, high - x), 0)
        }
        let fieldWidth = max(width - 2 * inset, 0)
        let fieldLeft = host.convert(CGPoint(x: x + inset, y: 0), to: nil).x
        let windowWidth = FormKit.window(of: host)?.frame.width ?? host.bounds.width
        let rtl = field.userInterfaceLayoutDirection == .rightToLeft
        let leading = rtl ? windowWidth - fieldLeft - fieldWidth : fieldLeft
        band?.expandedSearchPlace = (leading, fieldWidth, SearchPanelMetrics.fieldDrop)
        band?.layoutSubtreeIfNeeded()
        let filterX = rtl ? field.frame.minX + 2 : field.frame.maxX - 30
        field.filters.frame = CGRect(x: filterX, y: field.frame.midY - 14, width: 28, height: 28)
        if !field.drawsAsPanelRow {
            field.drawsAsPanelRow = true
        }
        if !Self.standsFrontmost(panel, in: host) {
            host.addSubview(panel, positioned: .above, relativeTo: nil)
        }
        let above = SearchPanelMetrics.aboveField
        let top = host.isFlipped ? max(resting.minY - above, host.bounds.minY) : min(resting.maxY + above, host.bounds.maxY)
        let roomBelow = host.isFlipped ? host.bounds.maxY - top : top - host.bounds.minY
        panel.hasQueryRow = true
        let height = panel.contentHeight(width: width, available: roomBelow)
        let y = host.isFlipped ? top : top - height
        panel.frame = CGRect(x: x, y: y, width: width, height: height)
        panel.layoutSubtreeIfNeeded()
    }

    /// The window was resized: an open panel is placed again on the next turn, once the band has laid the field out
    /// for the new width.
    private func windowResized() {
        guard !driver.panel.isHidden else {
            return
        }
        tasks.spawn { [weak self] in
            self?.window?.layoutIfNeeded()
            self?.placeDriverPanel()
        }
    }
}
