package import AppKit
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
/// search.onSubmit = { text, scope in results.search(text, scope: scope) }
/// ```
package final class SearchFieldController: NSObject, NSSearchFieldDelegate {
    /// The field.
    package let field: NSSearchField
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
    /// A message was chosen in the panel: the results open for the text with it chosen beside them.
    package var onOpenMessage: (String, SearchMessagePreview) -> Void = { _, _ in }
    /// Where the field searches.
    package private(set) var scope = SearchScopeChoice.everywhere
    /// The scoped conversation's name, while scoped.
    package private(set) var scopeName: SearchScopeName?
    /// The placeholder of an unscoped field: "Search all of example.org".
    package private(set) var basePlaceholder = ""
    /// Whether "Message @user:server" is offered for any user: the account can start a direct conversation (a guest
    /// cannot, DC 9.10).
    package var canMessage: (UserId) -> Bool = { _ in true }
    /// Whether the account has a direct conversation with a user, read off the main actor when `canMessage` refuses the
    /// user: a guest is offered "Message @user:server" only for a person it already has a direct conversation with
    /// (3.6.2, 3.13.3).
    package var directConversationExists: ((UserId) async -> Bool)?
    /// Return on the query row: search `text` in the scope.
    package var onSubmit: (String, SearchScopeChoice) -> Void = { _, _ in }
    /// A conversation suggestion was chosen.
    package var onOpenConversation: (RoomId) -> Void = { _ in }
    /// "Open #room:server" was chosen.
    package var onOpenAddress: (RoomAlias) -> Void = { _ in }
    /// "Go to message" (or conversation, or profile) was chosen for a pasted link.
    package var onOpenLink: (MatrixLink) -> Void = { _ in }
    /// "Message @user:server" was chosen.
    package var onMessage: (UserId) -> Void = { _ in }
    /// Escape: the field is cleared; the results close.
    package var onEscape: () -> Void = {}
    /// Focus entered the field from this responder (nil when unknown), which Escape gives focus back to.
    package var focusEntered: (NSResponder?) -> Void = { _ in }
    /// Whether the field has focus.
    package private(set) var focused = false
    /// The responder that held focus before the field took it, which Escape gives focus back to (3.6.6).
    package private(set) weak var returnResponder: NSResponder?
    /// The answers of `directConversationExists`, by user.
    private var directAnswers: [UserId: Bool] = [:]
    /// The users whose direct conversation is being looked up.
    private var directAsked: Set<UserId> = []
    /// The view the panel sits in.
    private weak var host: NSView?
    /// The window the field is in.
    private weak var window: NSWindow?
    /// Follows the window's first responder.
    private var responderObservation: NSKeyValueObservation?
    /// AppKit restarts the field editor while the band changes the field's style or size.
    private var placingPanel = false
    /// Follows the window's size, which the panel and the field's row are placed by again.
    private var resizeObservation: NotificationObservation?
    /// Follows the field's appearance, which the scope's words and padlock are coloured in.
    private var appearanceObservation: NSKeyValueObservation?
    /// The off-main reads.
    private let tasks: ModelTasks
    /// Counts `forgetAccount()`: a read started before the latest one hands back nothing.
    private var generation: UInt64 = 0

    /// A controller of `field`.
    package init(field: NSSearchField, census: ResourceCensus = .standalone()) {
        self.field = field
        tasks = ModelTasks(census: census)
        driver = SearchPanelDriver(field: field, census: census)
        super.init()
        field.delegate = self
        if let tokenField = field as? SearchTokenField {
            tokenField.tokenizer = { text in
                SearchFilterText(text).clauses.compactMap { clause in
                    guard case .filter(let modifier, _) = clause.kind else {
                        return nil
                    }
                    let kind: SearchFieldTokenKind
                    switch modifier.rawValue {
                    case "in": kind = .conversation
                    case "from", "with", "mentions": kind = .person
                    case "before", "after", "on", "during": kind = .date
                    default: kind = .other
                    }
                    return SearchFieldToken(range: NSRange(clause.range, in: text), kind: kind)
                }
            }
        }
        wireDriver()
        // The controller answers the field's action itself. Return reaches it through `doCommand(by:)`; the action is
        // sent only for the whole string (never while typing pauses): by the clear button, with the field empty, and by
        // an Accessibility confirm (VoiceOver, Voice Control, any Accessibility client), which acts as Return does.
        field.sendsWholeSearchString = true
        field.target = self
        field.action = #selector(fieldAction(_:))
        appearanceObservation = field.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.applyPlaceholder()
            }
        }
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

    /// Names the account in the placeholder: "Search all of example.org", or the full user ID when two signed-in
    /// accounts share the server.
    package func name(server: String, user: String?) {
        basePlaceholder = user.map { L10n.toolbarSearchPlaceholderUser(user: $0) } ?? L10n.toolbarSearchPlaceholder(server: server)
        applyPlaceholder()
    }

    /// Writes the open conversation into the query and focuses the field.
    package func findInConversation() {
        window?.makeFirstResponder(field)
        noteFocus()
        driver.writeOpenConversation()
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
        onSubmit = { _, _ in }
        onOpenConversation = { _ in }
        onOpenAddress = { _ in }
        onOpenLink = { _ in }
        onMessage = { _ in }
        onOpenProfile = { _ in }
        onOpenMessage = { _, _ in }
        driver.forgetAccount()
        people?.clear()
        people = nil
        directAnswers = [:]
        directAsked = []
        returnResponder = nil
        avatars = nil
        basePlaceholder = ""
        applyPlaceholder()
    }

    /// The results card's scope control chose `choice`.
    package func choose(_ choice: SearchScopeChoice, name: SearchScopeName?) {
        scope = choice
        scopeName = choice == .everywhere ? nil : name
        applyPlaceholder()
    }

    /// Shows the query in the field with the caret at the end.
    package func show(text: String) {
        driver.showQuery(text)
    }

    /// Clears the field, ends the scope and closes the panel.
    package func clear() {
        people?.clear()
        driver.resetConversationBadges()
        field.stringValue = ""
        scope = .everywhere
        scopeName = nil
        applyPlaceholder()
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
        driver.textChanged()
    }

    /// Routes commands from the native field editor to the panel while the editor retains focus.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if !driver.escape() {
                escape()
            }
            return true
        }
        return driver.command(commandSelector)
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

    /// Escape: clears the field and closes the panel and the results.
    package func escape() {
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
        return responder === field || responder === (field as? SearchTokenField)?.editor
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
        driver.canMessage = { [weak self] user in
            self?.offersMessage(to: user) ?? false
        }
        driver.placed = { [weak self] in
            self?.placeDriverPanel()
        }
        driver.run = { [weak self] text in
            self?.onSubmit(text, .everywhere)
        }
        driver.openConversation = { [weak self] room in
            self?.clear()
            self?.onOpenConversation(room)
        }
        driver.openAddress = { [weak self] alias in
            self?.clear()
            self?.onOpenAddress(alias)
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
        driver.openMessage = { [weak self] text, preview in
            self?.onOpenMessage(text, preview)
        }
    }

    /// Places the panel around the toolbar field while the native text editor remains in the band.
    /// Closing the panel restores the band's idle field width.
    private func placeDriverPanel() {
        placingPanel = true
        defer { placingPanel = false }
        let panel = driver.panel
        let row = field as? BandSearchField
        guard !panel.isHidden, let host else {
            band?.expandedSearchWidth = nil
            if row?.drawsAsPanelRow == true {
                row?.drawsAsPanelRow = false
            }
            return
        }
        let resting = field.convert(field.bounds, to: host)
        let leading = max(resting.minX - SearchPanelMetrics.fieldInset, SearchPanelMetrics.windowInset)
        let fieldInsets = 2 * SearchPanelMetrics.fieldInset
        let available = host.bounds.width - SearchPanelMetrics.windowInset - leading
        let wanted = max(min(panel.neededWidth, available), resting.width + fieldInsets)
        let fieldWidth = wanted - fieldInsets
        if band?.expandedSearchWidth != fieldWidth {
            band?.expandedSearchWidth = fieldWidth
            band?.layoutSubtreeIfNeeded()
        }
        if row?.drawsAsPanelRow == false {
            row?.drawsAsPanelRow = true
        }
        let grown = field.convert(field.bounds, to: host)
        // The band stops the grown field before Help, which the toolbar draws over the content: the panel ends 12 pt
        // after the field, so Help never sits on the panel's first row in a narrow window.
        let width = min(grown.width + fieldInsets, available)
        if !Self.standsFrontmost(panel, in: host) {
            host.addSubview(panel, positioned: .above, relativeTo: nil)
        }
        let top = host.isFlipped ? max(grown.minY - SearchPanelMetrics.fieldInset / 2, 0) : grown.maxY + SearchPanelMetrics.fieldInset / 2
        panel.fieldRowHeight = grown.height + SearchPanelMetrics.fieldInset
        let height = panel.contentHeight(width: width)
        let y = host.isFlipped ? top : top - height
        panel.frame = CGRect(x: leading, y: y, width: width, height: height)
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

    /// The placeholder: the account's, or "Search in #name" while scoped.
    private func applyPlaceholder() {
        guard let scopeName else {
            field.placeholderString = basePlaceholder
            return
        }
        let text = L10n.searchScopedPlaceholder(conversation: UserText(scopeName.text))
        if scopeName.isPrivate {
            // A private room's padlock leads its name, as in the composer's placeholder, in the words' own ink: the band
            // field's placeholder ink, light on the aubergine band.
            let attributes: [NSAttributedString.Key: Any] = [
                .font: field.font ?? FabricFont.font(size: 13.5, weight: .regular, design: .standard), .foregroundColor: ink(.theme(.railLabel)),
            ]
            field.placeholderAttributedString = SearchLockText.text(text, name: scopeName.name, attributes: attributes)
        } else {
            field.placeholderString = text
        }
    }

    /// `role` resolved in the field's appearance: one fixed colour for the words and the padlock among them, so the
    /// toolbar's vibrant drawing of a system colour, which the padlock's picture does not get, never sets them apart.
    private func ink(_ role: PaintRole) -> NSColor {
        FabricColor.resolved(role, in: DesignAppearance(field.effectiveAppearance)).color
    }

}
