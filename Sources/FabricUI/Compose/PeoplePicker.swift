internal import AppKit
internal import FabricAPI
package import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricSearch
internal import FabricComponents

/// Joins a people token field to its suggestions (DESIGN.md 3.17.1): typing searches the people model, the panel under
/// the field shows known people first and then the server's directory, ↑ ↓ move the highlight, Return or Tab adds the
/// highlighted person, and Return with no suggestion turns typed Matrix IDs into chips (a grey chip for text that is
/// not one).
///
/// ```swift
/// let picker = PeoplePicker(box: box, people: model.suggestions, server: "example.org")
/// body.addArrangedSubview(picker.panel)    // under the field; it takes room only while it shows
/// ```
///
/// In New Message's style (`PeoplePickerStyle.newMessage`) every row shows the user ID, a full Matrix ID that nobody
/// found is offered as typed. In every host, an empty or unavailable directory result explains how to continue by
/// typing the person's full Matrix ID.
@MainActor
package final class PeoplePicker {
    package let field: PeopleTokenField
    package let panel: PeopleSuggestionsView
    /// The people search, when the form has one.
    private let people: PeopleSuggestionsModel?
    /// The account's server, named while its directory is read.
    private let server: String
    /// Follows the people search.
    private var follower: FormFollower?
    /// Called after the chips change.
    package var onTokensChange: (([PersonToken]) -> Void)?
    var onQueryChange: ((String) -> Void)?
    /// Whether a typed email address becomes an email chip (the form invites by email), not a grey one.
    package var acceptsEmail: () -> Bool = { false }
    /// How the suggestions read.
    private let style: PeoplePickerStyle
    /// A snapshot of the current account's joined conversations. Empty in invitation forms.
    var recent: [ForwardRecipient] = []
    /// The sidebar supplied recents immediately, but only some of the rooms.
    package var loadingRooms = false
    private var roomsUnavailable = false
    private var returningToQuery: String?
    private var pausedQuery: String?

    /// A picker over `field`, searching `people` (none: only typed Matrix IDs), naming `server` while its directory is
    /// read, in `style`, its rows pictured from `photos`; the search's state is applied in the field's constraint passes.
    package init(
        field: PeopleTokenField, people: PeopleSuggestionsModel?, server: String, style: PeoplePickerStyle = .forms, photos: (any SuggestionPhotos)? = nil
    ) {
        self.field = field
        self.people = people
        self.server = server
        self.style = style
        panel = PeopleSuggestionsView(newMessage: style == .newMessage)
        field.photos = photos
        panel.photos = photos
        panel.isHidden = true
        panel.onChoose = { [weak self] suggestion in self?.choose(suggestion) }
        field.onTextChange = { [weak self] text in self?.typed(text) }
        field.onMoveHighlight = { [weak self] step in
            guard let self else { return false }
            if panel.isHidden, style == .newMessage { resumeSuggestions() }
            return !panel.isHidden && panel.moveHighlight(step)
        }
        field.onChoose = { [weak self] in
            guard let self else { return false }
            if panel.isHidden, isRoomQuery {
                resumeSuggestions()
                return true
            }
            if !panel.isHidden {
                if loadingRooms, !panel.userNavigated, isRoomQuery {
                    returningToQuery = field.text
                    return true
                }
                if let current = panel.current {
                    choose(current)
                    return true
                }
                if let room = panel.currentRoom {
                    panel.onRoom?(room)
                    return true
                }
                if isRoomQuery { return true }
                if style == .newMessage, panel.searching != nil {
                    returningToQuery = field.text
                    return true
                }
            }
            return commitTyped()
        }
        field.onTokensChange = { [weak self] tokens in
            if self?.pausedQuery != nil { self?.hideSuggestions() }
            self?.onTokensChange?(tokens)
            if tokens.isEmpty { self?.suggestRecent() }
        }
        if let people {
            follower = FormFollower(host: field) { [weak self] in
                self?.show(people.state)
            }
            field.onUpdateConstraints = { [weak self] in self?.follower?.update() }
            field.needsUpdateConstraints = true
        }
    }

    /// A picker over `box`'s field whose box draws its plain edge while the panel is open under it, as Slack's field does
    /// under its autocomplete (`channel-management/015`).
    package convenience init(box: PeopleFieldBox, people: PeopleSuggestionsModel?, server: String, photos: (any SuggestionPhotos)? = nil) {
        self.init(field: box.tokens, people: people, server: server, photos: photos)
        box.suggestionsShown = !panel.isHidden
        panel.onShownChange = { [weak box] shown in box?.suggestionsShown = shown }
    }

    /// Shows `suggestions` in the panel at once, highlighting `highlighted`, with the searching row when `searching` and
    /// `notice` at the end: what a person sees while typing.
    package func show(
        _ suggestions: [PersonSuggestion], highlighted: Int = 0, searching: Bool = false, notice: String? = nil, allowsRetry: Bool = false
    ) {
        let retry: (() -> Void)? = allowsRetry && people != nil ? { [weak self] in self?.retryDirectory() } : nil
        if !style.offersTypedID && notice != nil {
            let width = field.bounds.width - 2 * (PeopleSuggestionsView.rowInset - PeopleSuggestionsView.overhang)
            panel.noticeWrapWidth = width > 0 ? width : PeopleSuggestionsView.noticeWidth
        }
        panel.show(suggestions, selected: field.tokens, highlighted: highlighted, searching: searching ? server : nil, notice: notice, retry: retry)
        panel.isHidden = suggestions.isEmpty && !searching && notice == nil
    }

    /// Closes the suggestions and drops the search that runs (Escape with the panel open).
    package func hideSuggestions() {
        pausedQuery = nil
        returningToQuery = nil
        people?.clear()
        panel.isHidden = true
    }

    /// While writing, let the lookup finish without opening the list over the draft or
    /// acting on a Return from before the user left To.
    func pauseSuggestions() {
        returningToQuery = nil
        if !panel.isHidden, !field.text.isEmpty { pausedQuery = field.text }
        panel.isHidden = true
    }

    /// Keep the exact highlighted person or room, even if Return immediately follows focus.
    func resumeSuggestions() {
        guard panel.isHidden else { return }
        if pausedQuery == field.text {
            pausedQuery = nil
            panel.isHidden = false
            if let people, people.state != .none { show(people.state) }
        } else if field.text.isEmpty {
            suggestRecent()
        } else {
            typed(field.text)
        }
    }

    /// Recents are ready at first paint. A # query stays local and never contacts the people directory.
    func suggestRecent() {
        guard !recent.isEmpty, field.tokens.isEmpty, field.text.isEmpty else { return }
        let suggestions = Array(knownPeople(matching: "", chosen: []).prefix(5))
        let rooms = matchingRooms("")
        panel.show(suggestions, rooms: rooms)
        panel.isHidden = suggestions.isEmpty && rooms.isEmpty
    }

    private func matchingRooms(_ query: String) -> [ForwardRecipient] {
        let rooms = recent.filter { if case .room = $0.face { true } else { false } }
        return ForwardRecipientSearch.matching(query, in: rooms)
    }

    private var isRoomQuery: Bool {
        style == .newMessage && field.tokens.isEmpty && field.text.trimmingCharacters(in: .whitespaces).hasPrefix("#")
    }

    /// A local read may finish after the user chose a row, moved to the draft or dismissed the list.
    package func finishLoadingRooms(_ rooms: [ForwardRecipient]?) {
        loadingRooms = false
        roomsUnavailable = rooms == nil
        if let rooms {
            recent.removeAll { if case .room = $0.face { true } else { false } }
            recent += rooms
        }
        guard isRoomQuery, !panel.isHidden || pausedQuery == field.text else { return }
        let waiting = returningToQuery == field.text && !panel.isHidden && !panel.userNavigated
        returningToQuery = nil
        showRooms(keeping: panel.userNavigated ? panel.currentRoom : nil)
        if waiting, rooms != nil, panel.rows.count == 1, let room = panel.currentRoom {
            panel.onRoom?(room)
        }
    }

    package func roomUnavailable(_ room: RoomId) {
        recent.removeAll { $0.room == room }
        panel.show([], notice: L10n.detailsSharedRoomUnavailable())
        panel.isHidden = false
    }

    private func showRooms(keeping choice: RoomId? = nil) {
        let text = field.text.trimmingCharacters(in: .whitespaces)
        var rooms = matchingRooms(String(text.dropFirst()))
        var index = 0
        if let choice, let found = rooms.firstIndex(where: { $0.room == choice }) {
            let kept = rooms.remove(at: found)
            index = min(panel.highlighted, rooms.count)
            rooms.insert(kept, at: index)
        }
        let notice: String? = if !rooms.isEmpty { nil }
            else if loadingRooms { L10n.roomListLoading() }
            else if roomsUnavailable { L10n.searchPageUnavailable() }
            else { L10n.newMessageNoRoom() }
        panel.show([], rooms: rooms, highlighted: index, notice: notice)
    }

    private func knownPeople(matching query: String, chosen: Set<UserId>) -> [PersonSuggestion] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var seen = chosen
        var found: [PersonSuggestion] = []
        for entry in recent {
            guard case .person(let user, let photo) = entry.face, seen.insert(user).inserted else { continue }
            let localpart = user.rawValue.prefix { $0 != ":" }
            guard words.allSatisfy({ entry.name.localizedStandardContains($0) || localpart.localizedStandardContains($0) }) else { continue }
            found.append(PersonSuggestion(user: user, name: entry.name, showsUserID: true, photo: photo))
            if found.count == 8 { break }
        }
        return found
    }

    /// Draws the people search's state.
    private func show(_ state: PeopleSuggestions) {
        guard pausedQuery == nil else { return }
        let typed = field.text.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, !(style == .newMessage && typed.hasPrefix("#") && field.tokens.isEmpty) else { return }
        let chosen = Set(field.tokens.compactMap(\.user))
        switch state {
        case .none:
            panel.isHidden = true
        case .unavailable, .timedOut:
            var known = stillMatching(typed, chosen: chosen)
            known += knownPeople(matching: typed, chosen: chosen.union(known.map(\.user)))
            let exact = asTyped(typed, besides: known.map(\.user), chosen: chosen)
            display(known + exact, notice: L10n.peopleSearchDirectoryFailed(server: server), allowsRetry: true)
        case .searching:
            var kept = stillMatching(typed, chosen: chosen)
            let ids = chosen.union(kept.map(\.user))
            kept += knownPeople(matching: typed, chosen: ids)
            let typedRow = style.offersTypedID ? asTyped(typed, besides: kept.map(\.user), chosen: chosen) : []
            if kept.isEmpty {
                show(typedRow, searching: true)
            } else {
                let highlighted = panel.current.flatMap { current in kept.firstIndex { $0.user == current.user } } ?? 0
                show(kept + typedRow, highlighted: highlighted)
            }
        case .local(let people):
            var list = matches(people, typed: typed, chosen: chosen)
            guard !list.isEmpty else { return }
            if style.offersTypedID {
                list += asTyped(typed, besides: list.map(\.user), chosen: chosen)
            }
            // Return pressed before any suggestion was visible must await the full set.
            // Someone already navigating the local rows can choose directly.
            display(list)
        case .found(let people, let failure):
            var list = matches(people, typed: typed, chosen: chosen)
            let failed = if case .failed? = failure { true } else { false }
            if list.isEmpty || style.offersTypedID || failed {
                list += asTyped(typed, besides: list.map(\.user), chosen: chosen)
            }
            let notice: String? =
                if failed {
                    L10n.peopleSearchDirectoryFailed(server: server)
                } else if list.isEmpty {
                    L10n.peopleSearchNoMatch(server: server)
                } else {
                    nil
                }
            display(list, notice: notice, allowsRetry: failed)
            if returningToQuery == field.text, list.count == 1, let current = panel.current {
                choose(current)
            }
            returningToQuery = nil
        }
    }

    private func matches(_ people: [PersonResult], typed: String, chosen: Set<UserId>) -> [PersonSuggestion] {
        let found = people.filter { !chosen.contains($0.user) }
        var list = PersonSuggestion.list(found.map { ($0.user, $0.displayName?.revealForDisplay(), $0.photo) }, showsEveryID: style.showsEveryID)
        list += knownPeople(matching: typed, chosen: chosen.union(list.map(\.user)))
        return list
    }

    private func display(_ list: [PersonSuggestion], notice: String? = nil, allowsRetry: Bool = false) {
        let keepChoice = style != .newMessage || panel.userNavigated
        let selected = !panel.isHidden && keepChoice ? panel.current?.user : nil
        var rows = list
        let location = selected.flatMap { user in rows.firstIndex { $0.user == user } }
        var index = location ?? 0
        // New directory entries can push the chosen recent below the eight visible rows.
        // Hold that row under the pointer or arrow selection even as the list fills in.
        if panel.userNavigated, location != nil, index != panel.highlighted {
            let choice = rows.remove(at: index)
            index = min(panel.highlighted, rows.count)
            rows.insert(choice, at: index)
        }
        show(rows, highlighted: index, notice: notice, allowsRetry: allowsRetry)
    }

    /// The people the panel shows whose name or user ID (before its server) still holds every word of `typed`, kept
    /// while the search for it runs, so the list narrows in place as Slack's does rather than giving way to the
    /// searching row at each key.
    private func stillMatching(_ typed: String, chosen: Set<UserId>) -> [PersonSuggestion] {
        guard !panel.isHidden, panel.searching == nil else {
            return []
        }
        let words = typed.split(whereSeparator: \.isWhitespace).map(String.init)
        let kept = panel.suggestions.filter { suggestion in
            guard let name = suggestion.name, !chosen.contains(suggestion.user) else {
                return false
            }
            let localpart = suggestion.user.rawValue.dropFirst().prefix { $0 != ":" }
            return words.allSatisfy { name.localizedStandardContains($0) || localpart.localizedStandardContains($0) }
        }
        return PersonSuggestion.list(kept.map { ($0.user, $0.name, $0.photo) }, showsEveryID: style.showsEveryID)
    }

    /// The typed text as its own suggestion when it is a full Matrix ID that `found` does not hold and nobody chose
    /// yet: someone the account shares no room with and the directory does not list can still be messaged.
    private func asTyped(_ typed: String, besides found: [UserId], chosen: Set<UserId>) -> [PersonSuggestion] {
        guard let user = try? UserId(typed), !found.contains(user), !chosen.contains(user) else {
            return []
        }
        return [PersonSuggestion(user: user, name: nil, showsUserID: true)]
    }

    /// Repeats the current directory query without moving the native editor or committing its text.
    private func retryDirectory() {
        people?.search(field.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The typed text changed: search for it.
    private func typed(_ text: String) {
        onQueryChange?(text)
        panel.userNavigated = false
        pausedQuery = nil
        returningToQuery = nil
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            people?.clear()
            panel.isHidden = true
            suggestRecent()
            return
        }
        if isRoomQuery {
            people?.clear()
            showRooms()
            panel.isHidden = false
            return
        }
        if trimmed.hasSuffix(",") {
            _ = commitTyped()
            return
        }
        people?.search(trimmed)
        // Return can arrive in the same event turn. Replace the old selection before handling it.
        if style == .newMessage, people != nil { show(.searching) }
    }

    /// Adds `suggestion`'s chip, as a click, an Accessibility press, Return or Tab on its row does.
    package func choose(_ suggestion: PersonSuggestion) {
        var token = PersonToken(user: suggestion.user, name: suggestion.name, photo: suggestion.photo)
        if let name = suggestion.name, name != suggestion.user.rawValue {
            let key = DisplayNames.key(name)
            var matches = [suggestion.user: suggestion.user.rawValue]
            for other in panel.suggestions where other.name.map({ DisplayNames.key($0) }) == key {
                matches[other.user] = other.user.rawValue
            }
            for other in field.tokens where DisplayNames.key(other.name) == key {
                if let user = other.user { matches[user] = user.rawValue }
            }
            for entry in recent where DisplayNames.key(entry.name) == key {
                if case .person(let user, _) = entry.face { matches[user] = user.rawValue }
            }
            if matches.count > 1 {
                token.distinguishingAddress = RoomListItem.addressLabels(matches)[suggestion.user]?.compact
            }
        }
        field.add(token)
        people?.clear()
        panel.isHidden = true
    }

    /// Explains the correction at the point where an unresolvable recipient blocks submission.
    package func invalidRecipient(_ tokens: [PersonToken]) -> String? {
        guard let token = tokens.first(where: \.isUnknown) else { return nil }
        let format = acceptsEmail() ? "a full Matrix ID or email address" : "a full Matrix ID"
        return "Remove “\(token.name)” and enter \(format)."
    }

    /// Turns the typed text into chips, one per entry of `PeopleEntries` (a pasted "@a:x, @b:y" gives two, a typed
    /// "Alice Chen" one): a person for a Matrix ID, a grey chip otherwise; answers whether it made any. A form calls it
    /// before it sends, so people typed but not yet committed are never dropped.
    @discardableResult
    package func commitTyped() -> Bool {
        let entries = PeopleEntries.split(field.text)
        guard !entries.isEmpty else {
            return false
        }
        field.add(
            entries.map { entry in
                if let user = try? UserId(entry) {
                    return PersonToken(user: user, name: nil)
                }
                if acceptsEmail(), let address = try? ThreePidAddress(email: entry) {
                    return PersonToken(email: address.address)
                }
                return PersonToken(unknown: entry)
            })
        people?.clear()
        panel.isHidden = true
        return true
    }
}

/// How a people picker's suggestions read.
nonisolated package struct PeoplePickerStyle: Sendable, Equatable {
    /// Whether every row shows the user ID, not only one whose name another row shares.
    package let showsEveryID: Bool
    /// Whether the typed Matrix ID is also offered alongside other matches or while the directory is searched.
    package let offersTypedID: Bool

    /// The forms' style (3.17.2 step 3, Add People) shows user IDs where names collide.
    package static let forms = PeoplePickerStyle(showsEveryID: false, offersTypedID: false)
    /// New Message shows each user ID and offers a complete ID as typed.
    package static let newMessage = PeoplePickerStyle(showsEveryID: true, offersTypedID: true)
}
