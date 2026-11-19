package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricRichText
internal import FabricMedia
internal import FabricSearch
internal import FabricStrings

/// The toolbar's search field ([C63], DESIGN.md 3.6.1, 3.6.2): its placeholder naming the account, its scope (Find in
/// Conversation), the label at its trailing side saying what is searched, and the suggestions panel under it.
///
/// Focus shows the recents; each keystroke recomputes the typed rows off the main actor, the newest text's answer alone
/// applying; ↑, ↓, Return and Escape reach the panel through the field's `doCommand(by:)`, so the field keeps focus.
/// Return on the query row submits the search; on a conversation it opens it and clears the field; Escape clears the
/// field and closes the panel and the results.
///
/// ```swift
/// let search = SearchFieldController(field: toolbar.searchField)
/// search.attach(to: window, host: window.contentView!)
/// search.onSubmit = { text, scope in results.search(text, scope: scope) }
/// ```
package final class SearchFieldController: NSObject, NSSearchFieldDelegate {
    /// The field.
    package let field: NSSearchField
    /// The suggestions panel.
    package let suggestions = SearchSuggestionsView()
    /// Where people's photos come from (the account's, the sidebar's source), for the suggestions and the search panel, so
    /// a conversation shows the photo the sidebar shows; set by the window for each account it shows.
    package weak var avatars: (any RoomAvatarImages)? {
        didSet {
            suggestions.avatars = avatars
            driver.panel.avatars = avatars
            if oldValue !== avatars {
                driver.resetConversationBadges()
            }
        }
    }
    /// The panel a field drives until its window says otherwise: today's. The app's window turns the owner's order's panel
    /// on (`InterfaceParts.searchPanel`); a test's field keeps today's unless the test turns the new one on, as the results
    /// page's switch does.
    package static let defaultPanel = SearchPanelGeneration.current
    /// Which panel this field drives.
    package var panelGeneration = SearchFieldController.defaultPanel {
        didSet {
            hidePanel()
            if panelGeneration == .current {
                driver.resetConversationBadges()
            }
            applyScopeLabel()
        }
    }
    /// The owner's order's panel and what drives it.
    package let driver: SearchPanelDriver
    /// The band the field sits in, which widens it while it is the new panel's first row.
    package weak var band: ToolbarBandView?
    /// The people listed for the field's text: the ones this Mac knows at once, the homeserver's after a pause in
    /// typing (the owner's report of 2026-11-18: people he never wrote to did not appear).
    package var people: SearchPeopleLookup? {
        didSet {
            wirePeople()
        }
    }
    /// The panel that shows draws again whenever the people listed change; the new panel reads the same lookup.
    private func wirePeople() {
        driver.people = people
        people?.changed = { [weak self] in
            self?.peopleChanged()
        }
    }

    /// The people listed changed: today's panel refreshes, the new panel draws them.
    private func peopleChanged() {
        if panelGeneration == .current {
            refresh()
        } else {
            driver.peopleChanged()
        }
    }

    /// A person's profile was chosen in the new panel.
    package var onOpenProfile: (UserId) -> Void = { _ in }
    /// A message was chosen in the new panel: the results open for the text with it chosen beside them.
    package var onOpenMessage: (String, SearchMessagePreview) -> Void = { _, _ in }
    /// The label at the field's trailing side while it holds text.
    package let scopeLabel = NSTextField(labelWithString: "")
    /// Where the field searches.
    package private(set) var scope = SearchScopeChoice.everywhere
    /// The scoped conversation's name, while scoped.
    package private(set) var scopeName: SearchScopeName?
    /// The placeholder of an unscoped field: "Search all of example.org".
    package private(set) var basePlaceholder = ""
    /// The server the account is on, which the trailing label names while unscoped.
    package private(set) var serverName = ""
    /// Where the typed rows' conversations come from.
    package var describer: (any SearchResultsDescribing)?
    /// The account's most recently opened conversations, newest first.
    package var recents: () -> [RoomId] = { [] }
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
    /// Where Recent Photos come from: the gallery query over the recent conversations.
    package var recentPhotos: SearchRecentPhotos?
    /// Where the photos' thumbnails come from.
    package var files: (any MediaFiles)?
    /// The automatic download limit a thumbnail is fetched under.
    package var downloadLimit = AutomaticDownloadLimit.standardBytes
    /// A photo was clicked: Quick Look opens over the section's photos (the ones it shows) from that one (3.6.2).
    package var onOpenPhotos: ([SearchPhoto], Int) -> Void = { _, _ in }
    /// Focus entered the field from this responder (nil when unknown), which Escape gives focus back to.
    package var focusEntered: (NSResponder?) -> Void = { _ in }
    /// The texts the typed rows were asked for, in order (tests read that each keystroke asked).
    package private(set) var matchRequests: [String] = []
    /// What the panel shows.
    package var content: SearchSuggestionsContent {
        suggestions.content
    }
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
    /// Follows the window's size, which the new panel and the field's row are placed by again.
    private var resizeObservation: NotificationObservation?
    /// Follows the field's appearance, which the scope's words and padlock are coloured in.
    private var appearanceObservation: NSKeyValueObservation?
    /// The newest text's matches.
    private var matches: (text: String, value: [SearchConversation]) = ("", [])
    /// The recents' conversations, once read.
    private var recentConversations: [SearchConversation] = []
    /// The recent photos, once read, newest first (up to the grown section's 24).
    package private(set) var recentPhotoList: [SearchPhoto] = []
    /// Whether Show More grew Recent Photos to four rows.
    package private(set) var photosExpanded = false
    /// The decoded thumbnails, by event.
    private var pictures: [EventId: CGImage] = [:]
    /// The thumbnails asked for.
    private var picturesAsked: Set<EventId> = []
    /// Whether the field held text at the last change.
    private var hadText = false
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
        scopeLabel.font = FabricFont.font(size: 12.5, weight: .regular, design: .standard)
        scopeLabel.alignment = .right
        scopeLabel.isHidden = true
        scopeLabel.hideFromVoiceOver()
        field.addSubview(scopeLabel)
        suggestions.clicked = { [weak self] index in
            self?.act(on: index)
        }
        appearanceObservation = field.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.applyPlaceholder()
                self?.applyScopeLabel()
            }
        }
        suggestions.showMore = { [weak self] in
            self?.showMorePhotos()
        }
        suggestions.photoClicked = { [weak self] photo in
            guard let self, let index = self.suggestions.photosRow?.photos.firstIndex(where: { $0.event == photo.event }) else {
                return
            }
            self.openPhoto(at: index)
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
        serverName = server
        basePlaceholder = user.map { L10n.toolbarSearchPlaceholderUser(user: $0) } ?? L10n.toolbarSearchPlaceholder(server: server)
        applyPlaceholder()
    }

    /// Find in Conversation: scopes the field to `room`, named `name` as the composer's placeholder writes it, and
    /// focuses it.
    package func scope(to room: RoomId, name: SearchScopeName) {
        guard panelGeneration == .current else {
            window?.makeFirstResponder(field)
            noteFocus()
            driver.writeOpenConversation()
            return
        }
        scope = .conversation(room)
        scopeName = name
        applyPlaceholder()
        window?.makeFirstResponder(field)
        noteFocus()
        refresh()
    }

    /// Reads whether the field has focus now: a command that focused it calls this, as the window's own focus changes
    /// do.
    package func noteFocus(from previous: NSResponder? = nil) {
        firstResponderChanged(window?.firstResponder, from: previous)
    }

    /// Forgets the account: its answers, what it read of it (recents, recent photos, thumbnails, matches) and where it
    /// reads them from (the describer, the recents, Recent Photos, the files), its reads still on their way (cancelled,
    /// and their answers dropped), the actions that act for it, and the placeholder naming it. Until another account's
    /// search is configured the field reads and offers nothing, and another account's search starts with none of it.
    package func forgetAccount() {
        tasks.cancelAll()
        generation &+= 1
        describer = nil
        recents = { [] }
        canMessage = { _ in false }
        directConversationExists = nil
        recentPhotos = nil
        files = nil
        onSubmit = { _, _ in }
        onOpenConversation = { _ in }
        onOpenAddress = { _ in }
        onOpenLink = { _ in }
        onMessage = { _ in }
        onOpenPhotos = { _, _ in }
        onOpenProfile = { _ in }
        onOpenMessage = { _, _ in }
        driver.feeds = SearchPanelFeeds()
        people?.clear()
        people = nil
        directAnswers = [:]
        directAsked = []
        returnResponder = nil
        matches = ("", [])
        recentConversations = []
        recentPhotoList = []
        photosExpanded = false
        pictures = [:]
        picturesAsked = []
        serverName = ""
        basePlaceholder = ""
        applyPlaceholder()
        applyScopeLabel()
        hidePanel()
    }

    /// Show More: Recent Photos grows in place to four rows.
    package func showMorePhotos() {
        photosExpanded = true
        refresh()
    }

    /// The results card's scope control chose `choice`.
    package func choose(_ choice: SearchScopeChoice, name: SearchScopeName?) {
        scope = choice
        scopeName = choice == .everywhere ? nil : name
        applyPlaceholder()
        applyScopeLabel()
    }

    /// Shows `text` in the field as if typed, the caret after it.
    package func show(text: String) {
        if panelGeneration == .ordered {
            driver.showQuery(text)
            hadText = !text.isEmpty
            return
        }
        field.stringValue = text
        hadText = !text.isEmpty
        (window?.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        applyScopeLabel()
    }

    /// Clears the field, ends the scope and closes the panel.
    package func clear() {
        matches = ("", [])
        people?.clear()
        driver.resetConversationBadges()
        field.stringValue = ""
        hadText = false
        scope = .everywhere
        scopeName = nil
        applyPlaceholder()
        applyScopeLabel()
        hidePanel()
    }

    /// Shows the panel for the field's text and focus.
    package func refresh() {
        let text = field.stringValue
        applyScopeLabel()
        guard focused else {
            hidePanel()
            return
        }
        guard panelGeneration == .current else {
            driver.textChanged(selectFirst: false)
            return
        }
        // While the new text's matches are on their way, the last answer's stay listed: dropping them for an instant
        // collapsed the panel to its query row and grew it again with every letter (the owner's report of 2026-11-18,
        // "the app seems to be full of these flickers"). An answer for an older text is still never applied
        // (`matched(_:for:)`), and the matches go with the text (`clear()`, an emptied field).
        let matched = text.isEmpty ? [] : matches.value
        let content = SearchSuggestionRules.content(
            text: text, scoped: scope != .everywhere, recents: recentConversations, photos: recentPhotoList, photosExpanded: photosExpanded,
            matches: matched,
            canMessage: { [weak self] user in self?.offersMessage(to: user) ?? false }, people: scope == .everywhere ? (people?.people ?? []) : [])
        show(content)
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

    /// The text changed: the first row is selected, the typed rows are asked for again, and clearing the text ends the
    /// scope.
    package func controlTextDidChange(_ obj: Notification) {
        guard panelGeneration == .current else {
            focused = true
            hadText = !field.stringValue.isEmpty
            driver.textChanged()
            return
        }
        if let photo = suggestions.photoFocus, field.stringValue == " " {
            // Space on a Recent Photo opens Quick Look over the section's photos (3.6.2); the field keeps the keyboard, so
            // the space it typed is taken back.
            field.stringValue = ""
            openPhoto(at: photo)
            return
        }
        let text = field.stringValue
        focused = true
        if text.isEmpty, hadText, scope != .everywhere {
            scope = .everywhere
            scopeName = nil
            applyPlaceholder()
        }
        hadText = !text.isEmpty
        if text.isEmpty {
            matches = ("", [])
        }
        askForMatches(text)
        if scope == .everywhere {
            people?.ask(text)
        }
        refresh()
    }

    /// ↑ and ↓ move the selection, Return acts on it, Escape clears the field and closes the panel and the results.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard panelGeneration == .current else {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if !driver.escape() {
                    escape()
                }
                return true
            }
            return driver.command(commandSelector)
        }
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            move(by: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            move(by: -1)
            return true
        case #selector(NSResponder.moveLeft(_:)) where suggestions.photoFocus != nil:
            movePhoto(by: -1)
            return true
        case #selector(NSResponder.moveRight(_:)) where suggestions.photoFocus != nil:
            movePhoto(by: 1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            confirm()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            escape()
            return true
        default:
            return false
        }
    }

    /// The field's action: an Accessibility confirm acts as Return does (a query typed is submitted, or the row the
    /// arrows chose is acted on); the clear button sends it with the field empty, which the text change already
    /// handled, so an empty field does nothing.
    @objc private func fieldAction(_ sender: NSSearchField) {
        guard !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        guard panelGeneration == .current else {
            driver.confirm()
            return
        }
        confirm()
    }

    /// Return, or an Accessibility confirm: grows Recent Photos when the arrows are on Show More (the keyboard then on
    /// the first photo), opens the photo the arrows are on, else acts on the selected row.
    package func confirm() {
        if suggestions.showMoreFocused {
            showMorePhotos()
            suggestions.focusPhoto(0)
        } else if let photo = suggestions.photoFocus {
            openPhoto(at: photo)
        } else {
            act(on: suggestions.selection)
        }
    }

    /// Returns once every read the field started has handed its answer back (tests).
    package func settled() async {
        await tasks.settled()
    }

    /// Escape: clears the field and closes the panel and the results.
    package func escape() {
        clear()
        onEscape()
    }

    /// Moves the selection by `step`, within the selectable rows; ↓ past the last row goes on to Show More where Recent
    /// Photos offers it, then to the photos, and ↑ and ↓ there move a row of photos, ↑ from the first row going back
    /// through Show More to the last conversation.
    package func move(by step: Int) {
        let count = suggestions.content.selectableCount
        let photos = suggestions.photosRow?.photos.count ?? 0
        let offersShowMore = suggestions.showMoreLink != nil
        if suggestions.showMoreFocused {
            if step > 0, photos > 0 {
                suggestions.focusPhoto(0)
            } else if step < 0, count > 0 {
                suggestions.focusShowMore(false)
                suggestions.select(count - 1)
            }
            return
        }
        if let photo = suggestions.photoFocus {
            let target = photo + step * SearchSuggestionRules.photoRow
            if target >= 0 {
                if target < photos {
                    suggestions.focusPhoto(target)
                }
            } else if offersShowMore {
                suggestions.focusShowMore(true)
            } else if count > 0 {
                suggestions.focusPhoto(nil)
                suggestions.select(count - 1)
            }
            return
        }
        if step > 0, photos > 0, count == 0 || suggestions.selection == count - 1 {
            if !suggestions.focusShowMore(true) {
                suggestions.focusPhoto(0)
            }
            return
        }
        guard count > 0 else {
            return
        }
        suggestions.select(min(max(suggestions.selection + step, 0), count - 1))
        if suggestions.selection < 0 {
            suggestions.select(0)
        }
    }

    /// ← and → on Recent Photos: the photo before or after, staying at either end.
    private func movePhoto(by step: Int) {
        guard let photo = suggestions.photoFocus, let photos = suggestions.photosRow?.photos else {
            return
        }
        suggestions.focusPhoto(min(max(photo + step, 0), photos.count - 1))
    }

    /// Opens Quick Look over the section's shown photos from the one at `index` (3.6.2).
    private func openPhoto(at index: Int) {
        guard let shown = suggestions.photosRow?.photos, shown.indices.contains(index) else {
            return
        }
        onOpenPhotos(shown, index)
    }

    /// Acts on the selectable row at `index`.
    package func act(on index: Int) {
        switch suggestions.content {
        case .hidden:
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                submit(text)
            }
        case .recents(let recents, _, _):
            guard recents.indices.contains(index) else {
                return
            }
            let room = recents[index].room
            clear()
            onOpenConversation(room)
        case .typing(let rows):
            guard rows.indices.contains(index) else {
                return
            }
            switch rows[index] {
            case .query(let text):
                submit(text)
            case .conversation(let conversation):
                clear()
                onOpenConversation(conversation.room)
            case .openAddress(let alias):
                clear()
                onOpenAddress(alias)
            case .openLink(let link):
                clear()
                onOpenLink(link.link)
            case .person(let person):
                clear()
                onOpenProfile(person.user)
            case .messagePerson(let user):
                clear()
                onMessage(user)
            }
        }
    }

    /// Submits `text`: the panel closes and the field keeps the text.
    private func submit(_ text: String) {
        hidePanel()
        onSubmit(text, scope)
    }

    /// Asks for the conversations matching `text`; only the newest text's answer applies.
    private func askForMatches(_ text: String) {
        guard let describer, !text.isEmpty, scope == .everywhere else {
            return
        }
        matchRequests.append(text)
        let asked = generation
        tasks.spawn { [weak self] in
            let found = await describer.conversations(matching: text)
            guard let self, self.generation == asked else {
                return
            }
            self.matched(found, for: text)
        }
    }

    /// Takes the conversations matching `text`.
    private func matched(_ found: [SearchConversation], for text: String) {
        guard text == field.stringValue else {
            return
        }
        matches = (text, found)
        refresh()
    }

    /// The first responder changed from `previous`: the field's focus shows the recents and remembers where focus was;
    /// any other responder closes the panel.
    private func firstResponderChanged(_ responder: NSResponder?, from previous: NSResponder?) {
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
            if panelGeneration == .current {
                readRecents()
            }
        }
        guard panelGeneration == .current else {
            if now {
                driver.focused()
            } else {
                driver.unfocused()
            }
            return
        }
        refresh()
    }

    /// Whether `responder` is the field or its field editor.
    private func isField(_ responder: NSResponder?) -> Bool {
        responder === field || ((responder as? NSTextView).map { $0.delegate === field } ?? false)
    }

    /// Reads the recents' conversations and the recent photos of the conversations opened last.
    private func readRecents() {
        let opened = recents()
        let asked = generation
        if let describer {
            let rooms = Array(opened.prefix(SearchSuggestionRules.recentLimit))
            tasks.spawn { [weak self] in
                let found = await describer.conversations(of: rooms)
                guard let self, self.generation == asked else {
                    return
                }
                self.recentsRead(found.filter { $0.membership != .other })
            }
        }
        if let recentPhotos {
            let rooms = Array(opened.prefix(Self.photoRooms))
            tasks.spawn { [weak self] in
                let photos = await recentPhotos.photos(in: rooms, limit: SearchSuggestionRules.photoLimit)
                guard let self, self.generation == asked else {
                    return
                }
                self.photosRead(photos)
            }
        }
    }

    /// The recently opened conversations Recent Photos are read from.
    static let photoRooms = 12

    /// Takes the recent photos and asks for their thumbnails.
    private func photosRead(_ photos: [SearchPhoto]) {
        recentPhotoList = photos
        photos.forEach(askForPicture)
        refresh()
    }

    /// Asks the media repository for `photo`'s thumbnail once and follows it through passing failures
    /// (`SearchThumbnailStep`); a decoded one shows on its tile.
    private func askForPicture(_ photo: SearchPhoto) {
        guard let files, let media = photo.media, !picturesAsked.contains(photo.event), let pixels = try? TargetPixels(144),
            case .request(let request) = GalleryMediaRequests.thumbnail(of: GalleryEntry(media), pixels: pixels, automaticLimit: downloadLimit)
        else {
            return
        }
        picturesAsked.insert(photo.event)
        let event = photo.event
        let asked = generation
        tasks.spawn { [weak self] in
            let subscription = await files.subscribe(request, for: MediaConsumer())
            following: for await state in subscription.states {
                switch SearchThumbnailStep.after(state) {
                case .show(let image):
                    if let self, self.generation == asked {
                        self.pictureDecoded(image, for: event)
                    }
                    break following
                case .stop:
                    break following
                case .keepFollowing:
                    continue
                }
            }
            await files.release(subscription)
        }
    }

    /// Shows a decoded thumbnail on its tile.
    private func pictureDecoded(_ picture: CGImage, for event: EventId) {
        pictures[event] = picture
        suggestions.show(picture, for: event)
    }

    /// Takes the recents.
    private func recentsRead(_ found: [SearchConversation]) {
        recentConversations = found
        refresh()
    }

    /// Shows `content` under the field.
    private func show(_ content: SearchSuggestionsContent) {
        let first: Int = if case .recents = content { -1 } else { 0 }
        let selection = content == suggestions.content ? suggestions.selection : first
        suggestions.pictures = pictures
        suggestions.photosAvailable = recentPhotoList.count
        suggestions.show(content, selection: min(selection, content.selectableCount - 1))
        guard !suggestions.isHidden, let host else {
            return
        }
        if !Self.standsFrontmost(suggestions, in: host) {
            host.addSubview(suggestions, positioned: .above, relativeTo: nil)
        }
        suggestions.frame = Self.frame(of: field.convert(field.bounds, to: host), height: suggestions.contentHeight, in: host)
        suggestions.layoutSubtreeIfNeeded()
    }

    /// Whether `panel` already stands over everything else of `host`: last in `host`, or last among the views a page
    /// covering `host` keeps waiting under it (`FieldCover`'s hidden holder, a view of `host`), where it is back on top
    /// when the page goes. Adding it again then would only move it out from under the page and back on every refresh.
    package static func standsFrontmost(_ panel: NSView, in host: NSView) -> Bool {
        host.subviews.last === panel || host.subviews.contains { $0.isHidden && $0.subviews.last === panel }
    }

    /// Hides the panel.
    private func hidePanel() {
        suggestions.show(.hidden, selection: 0)
        if !driver.panel.isHidden {
            driver.hide()
        }
    }

    /// Connects the new panel's actions to the field's, and places it under the field when it shows.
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

    /// Places the new panel as one surface with the field, as Slack's field grows into its panel (`search/005` to
    /// `search/008`): the field widens in the band and draws as the panel's first row, and the panel, frontmost over the
    /// host, starts above the field's top with the field's row as its first, its leading edge 12 pt before the field's,
    /// 720 pt wide where the window has room and kept 8 pt inside it. A hidden panel gives the field back to the band.
    private func placeDriverPanel() {
        let panel = driver.panel
        let row = field as? BandSearchField
        guard !panel.isHidden, let host else {
            band?.expandedSearchWidth = nil
            row?.drawsAsPanelRow = false
            return
        }
        let resting = field.convert(field.bounds, to: host)
        let leading = max(resting.minX - Self.rowInset, 8)
        let wanted = max(min(panel.neededWidth, host.bounds.width - 8 - leading), resting.width + 2 * Self.rowInset)
        if band?.expandedSearchWidth != wanted - 2 * Self.rowInset {
            band?.expandedSearchWidth = wanted - 2 * Self.rowInset
            band?.layoutSubtreeIfNeeded()
        }
        row?.drawsAsPanelRow = true
        let grown = field.convert(field.bounds, to: host)
        // The band stops the grown field before Help, which the toolbar draws over the content: the panel ends 12 pt
        // after the field, so Help never sits on the panel's first row in a narrow window.
        let width = min(grown.width + 2 * Self.rowInset, host.bounds.width - 8 - leading)
        if !Self.standsFrontmost(panel, in: host) {
            host.addSubview(panel, positioned: .above, relativeTo: nil)
        }
        let top = host.isFlipped ? max(grown.minY - Self.rowInset / 2, 0) : grown.maxY + Self.rowInset / 2
        panel.fieldRowHeight = grown.height + Self.rowInset
        let height = panel.contentHeight(width: width)
        let y = host.isFlipped ? top : top - height
        panel.frame = CGRect(x: leading, y: y, width: width, height: height)
        panel.layoutSubtreeIfNeeded()
    }

    /// The window was resized: an open new panel is placed again on the next turn, once the band has laid the field out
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

    /// The field's inset in the panel's first row: 12 pt from the panel's leading edge, 6 pt above and below.
    static let rowInset: CGFloat = 12

    /// The panel's frame in `host` for a field at `field`: its leading edge on the field's, 6 pt below it, as wide as the
    /// field but at least 560 pt, kept 8 pt inside the host.
    package static func frame(of field: CGRect, height: CGFloat, in host: NSView) -> CGRect {
        let width = min(max(field.width, SearchSuggestionsView.minimumWidth), max(host.bounds.width - 16, 0))
        let x = min(max(field.minX, 8), max(host.bounds.width - 8 - width, 8))
        let y = host.isFlipped ? field.maxY + SearchSuggestionsView.gap : field.minY - SearchSuggestionsView.gap - height
        return CGRect(x: x, y: y, width: width, height: height)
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

    /// The trailing label while the field holds text and Find in Conversation scoped it: "in #name", in the band
    /// field's secondary ink (`BandSearchField.secondaryInk`: `railLabel`, slightly translucent in light), Slack's light
    /// words on its aubergine field in both appearances. A search of the whole account shows no label: Slack's field
    /// holds only the query and the clear button, so the server's name is never drawn beside the query. The owner's
    /// order shows none at all: the text is the query, `in:` included (S1, Q9).
    private func applyScopeLabel() {
        let text = field.stringValue
        guard !text.isEmpty, panelGeneration == .current, let scopeName else {
            scopeLabel.isHidden = true
            return
        }
        let secondary = BandSearchField.secondaryInk(in: DesignAppearance(field.effectiveAppearance))
        scopeLabel.textColor = secondary
        let words = L10n.searchScopedLabel(conversation: UserText(scopeName.text))
        if scopeName.isPrivate {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: scopeLabel.font ?? FabricFont.font(size: 12.5, weight: .regular, design: .standard), .foregroundColor: secondary,
            ]
            scopeLabel.attributedStringValue = SearchLockText.text(words, name: scopeName.name, attributes: attributes)
        } else {
            scopeLabel.stringValue = words
        }
        scopeLabel.sizeToFit()
        let width = min(scopeLabel.frame.width, field.bounds.width / 2)
        let typed = (text as NSString).size(withAttributes: [.font: field.font ?? FabricFont.font(size: 13.5, weight: .regular, design: .standard)]).width
        // The label gives way to the text: it shows only while both fit between the magnifier and the clear button.
        scopeLabel.isHidden = 26 + typed + 12 + width + 26 > field.bounds.width
        let atLeftEnd = clearButtonIsAtLeftEnd
        scopeLabel.alignment = atLeftEnd ? .left : .right
        scopeLabel.frame = CGRect(
            x: atLeftEnd ? 26 : field.bounds.width - 26 - width, y: (field.bounds.height - scopeLabel.frame.height) / 2, width: width,
            height: scopeLabel.frame.height)
    }

    /// Whether the field's clear button, which ends the field's trailing side, sits at its left end: a right-to-left
    /// field mirrors its cell, its text starting from the right and its clear button at the left, and the label then
    /// sits right of the clear button, clear of the text (W13.2's Arabic S4 drew "glass" over "example.org" while the
    /// label kept the right end). The cell's own place for the button is read, so the label follows whichever side the
    /// cell draws it on.
    private var clearButtonIsAtLeftEnd: Bool {
        guard let cell = field.cell as? NSSearchFieldCell else {
            return false
        }
        let clear = cell.cancelButtonRect(forBounds: field.bounds)
        return !clear.isEmpty && clear.midX < field.bounds.midX
    }
}
