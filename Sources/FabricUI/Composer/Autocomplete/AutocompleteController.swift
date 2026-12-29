internal import FabricStrings
internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricRichText

/// The composer's autocomplete (ES 1.8.6 rule 4, I18N-03): finds the query at the caret after each committed change,
/// asks the source off the main actor for at most 50 suggestions, cancelling the previous request, and shows them in
/// a popup that never takes key status. While the popup shows, the composer's key rules hand it the arrows, Tab,
/// Return and Escape through `doCommand(by:)`.
///
/// ```swift
/// autocomplete.textChanged(in: textView)          // after a committed change, never while text is marked
/// autocomplete.handle(.accept, in: textView)      // a key the popup owns
/// ```
final class AutocompleteController {
    /// The most suggestions one query returns.
    static let limit = 50

    /// Where suggestions come from.
    private let source: any AutocompleteSource
    let popup: AutocompletePopup
    /// The text view the query was typed in, which a clicked or pressed suggestion goes into.
    private weak var textView: ComposerTextView?
    /// The running request; replaced, and so cancelled, by each change.
    private var request = ModelTasks()
    /// The query being completed.
    private(set) var query: AutocompleteQuery?
    private(set) var suggestions: [AutocompleteSuggestion] = []
    /// The query that produced the visible choices. A newer lookup can be pending while these still draw.
    private var displayedQuery: AutocompleteQuery?
    /// The visible choice accepted while the last keystroke's local matches were still arriving.
    private var pendingChoice: AutocompleteInsertion?
    /// The selected suggestion's index.
    private(set) var selection = 0
    /// Keyboard movement strengthens the selection. The Enter keycap already marks the default row.
    private(set) var engaged = false
    /// The number of the latest query, so a late answer to an earlier one is dropped.
    private var generation: UInt64 = 0
    /// The screen rectangle of the caret's line, supplied by the window's owner.
    var anchor: () -> NSRect? = { nil }
    /// The composer's glass on screen, which the panel sits above (DESIGN.md 3.11.9), once the composer is drawn.
    var composerFrame: () -> NSRect? = { nil }
    /// The top of the composer's first text line on screen while its formatting bar shows, which the panel covers.
    var textTop: () -> CGFloat? = { nil }
    /// Whether the composer's conversation is encrypted, which adds the line saying custom emoji are not (C58).
    var encrypted: () -> Bool = { false }
    /// Requests whose answer has not been applied or dropped yet.
    private var requestsInFlight = 0
    /// Waiters for every request to settle.
    private var settleWaiters: [TrackedResumer<Void, Never>] = []

    /// A controller over `source` whose popup is shown as `presentation` says.
    init(source: any AutocompleteSource, presentation: SurfacePresentation, hidesWhileInactive: Bool = true) {
        self.source = source
        popup = AutocompletePopup(presentation: presentation, hidesWhileInactive: hidesWhileInactive)
        popup.onChoose = { [weak self] index in
            self?.choose(index)
        }
    }

    var visibility: PopupVisibility {
        suggestions.isEmpty ? .hidden : .visible
    }

    /// Reads the query at the caret and starts a request for it, cancelling the previous one.
    func textChanged(in view: ComposerTextView) {
        textView = view
        pendingChoice = nil
        request.cancelAll()
        request = ModelTasks()
        generation &+= 1
        let current = generation
        let caret = view.selectedRange()
        guard caret.length == 0, let found = Self.query(in: view, at: caret.location) else {
            dismiss()
            return
        }
        query = found
        let source = self.source
        requestsInFlight += 1
        request.spawn { [weak self, weak view] in
            let results = await source.suggestions(for: found, limit: Self.limit)
            guard let self else {
                return
            }
            defer { self.requestSettled() }
            guard let view, self.generation == current, !Task.isCancelled else {
                return
            }
            let local = Array(results.prefix(Self.limit))
            if let choice = self.pendingChoice, let match = local.firstIndex(where: { $0.insertion == choice }) {
                self.suggestions = local
                self.selection = match
                self.displayedQuery = found
                self.accept(in: view)
                return
            }
            self.pendingChoice = nil
            self.show(local, for: view)
            guard found.kind == .member, local.count < Self.limit, let directory = source as? any MemberDirectorySuggestions else { return }
            let extra = await directory.directorySuggestions(for: found.text, after: local, limit: Self.limit - local.count)
            guard self.generation == current, !Task.isCancelled, !extra.isEmpty else { return }
            self.show(local + extra.prefix(Self.limit - local.count), for: view, selecting: self.selection)
        }
    }

    /// Waits until every request has been answered and applied or dropped (tests wait on this real signal), or until
    /// the waiting task is cancelled: a request never answered then leaves a cancelled waiter free to go on
    /// (CR-W13-152).
    func requestsSettled() async {
        guard requestsInFlight > 0 else {
            return
        }
        await TrackedContinuation.wait(endingOnCancelWith: ()) { (resumer: TrackedResumer<Void, Never>) in
            settleWaiters.append(resumer)
        }
    }

    /// One request settled.
    private func requestSettled() {
        requestsInFlight -= 1
        guard requestsInFlight == 0 else {
            return
        }
        let waiters = settleWaiters
        settleWaiters.removeAll()
        waiters.forEach { $0.resume(returning: ()) }
    }

    /// Carries out a key the popup owns.
    func handle(_ command: AutocompleteCommand, in view: ComposerTextView) {
        switch command {
        case .previous, .next:
            engage()
            select(selection + (command == .next ? 1 : -1))
        case .accept: accept(in: view)
        case .completeWord: accept(in: view, completingWord: true)
        case .dismiss: dismiss()
        }
    }

    /// A click or an Accessibility press on the suggestion at `index`: it is accepted as Tab or Return accepts the
    /// selected one, into the text view the query was typed in.
    func choose(_ index: Int) {
        guard let textView, suggestions.indices.contains(index) else {
            return
        }
        select(index)
        accept(in: textView)
    }

    /// Replaces the query with the selected suggestion.
    func accept(in view: ComposerTextView, completingWord: Bool = false) {
        guard let query, suggestions.indices.contains(selection) else {
            dismiss()
            return
        }
        let caret = view.selectedRange()
        guard caret.length == 0, !view.hasMarkedText(), Self.query(in: view, at: caret.location) == query else {
            dismiss()
            return
        }
        let suggestion = suggestions[selection]
        if displayedQuery != query {
            guard let displayedQuery, displayedQuery.kind == query.kind,
                displayedQuery.range.location == query.range.location else { return }
            if completingWord, query.kind == .member, query.text.hasPrefix(displayedQuery.text),
                case .pill(.user(let user), let name) = suggestion.insertion {
                // Tab and the next word can arrive before the refreshed list.
                // Never transfer a choice to a different person. If the visible
                // name stopped matching, leave the literal handle unlinked.
                guard MentionCandidates.matchesMember(query.text, name: name, user: user) else {
                    dismiss()
                    view.insertCompletion("", replacing: caret)
                    return
                }
            } else {
                // Return, a click, and permission-dependent completions wait
                // for the same target to be confirmed by the latest lookup.
                pendingChoice = suggestion.insertion
                return
            }
        }
        let choices = suggestions
        dismiss()
        switch suggestion.insertion {
        case .pill(let target, let display):
            let key = DisplayNames.key(display)
            let ambiguous = choices.contains { item in
                guard case .pill(let other, let name) = item.insertion, case .user = other, target != other else { return false }
                return DisplayNames.key(name) == key
            }
            view.insertPill(target, displayText: display, replacing: query.range, showID: ambiguous)
        case .text(let text): view.insertCompletion(text, replacing: query.range, command: query.kind == .command)
        case .emote(let image): view.insertEmote(image, replacing: query.range)
        }
    }

    /// Hides the popup and forgets the query; a pending request is cancelled.
    func dismiss() {
        request.cancelAll()
        query = nil
        displayedQuery = nil
        pendingChoice = nil
        suggestions = []
        selection = 0
        engaged = false
        popup.close()
    }

    /// Shows `results` for the current query.
    private func show(_ results: [AutocompleteSuggestion], for view: ComposerTextView, selecting index: Int = 0) {
        if displayedQuery?.text != query?.text || displayedQuery?.kind != query?.kind { engaged = false }
        displayedQuery = query
        suggestions = results
        selection = index
        guard !results.isEmpty else {
            popup.close()
            return
        }
        let commands = results.first?.title.hasPrefix("/") == true
        let listsPackImages = results.contains { if case .packImage = $0.leading { true } else { false } }
        let footer = listsPackImages && encrypted() ? L10n.autocompleteEmoteUnencrypted() : nil
        let composer = composerFrame()
        let emoji = query?.kind == .emoji
        let footerHeight = footer.map { SuggestionFooter.height(of: $0, width: SuggestionPlacement.panelWidth(commands: commands, emoji: emoji, composer: composer)) } ?? 0
        let placement = SuggestionPlacement(
            caret: anchor(), composer: composer, textTop: textTop(), rows: results.count, sections: AutocompletePopup.sectionCount(in: results), commands: commands,
            emoji: emoji, footerHeight: footerHeight)
        popup.images = view.emoteImages
        popup.show(results, typed: query?.text ?? "", selected: selection, at: placement, footer: footer, kind: query?.kind, engaged: engaged)
    }

    /// The arrow keys take over the choice, the default row becoming the bar.
    private func engage() {
        guard !engaged, !suggestions.isEmpty else { return }
        engaged = true
        popup.engage()
    }

    /// Moves the selection, wrapping around.
    private func select(_ index: Int) {
        pendingChoice = nil
        guard !suggestions.isEmpty else {
            return
        }
        selection = (index % suggestions.count + suggestions.count) % suggestions.count
        popup.select(selection)
    }

    private static func query(in view: ComposerTextView, at caret: Int) -> AutocompleteQuery? {
        // One preceding unit distinguishes a real trigger at the window's edge from the middle of a word.
        let start = max(0, caret - AutocompleteTrigger.memberLookBehind - 1)
        let recent = (view.string as NSString).substring(with: NSRange(location: start, length: caret - start))
        guard let query = AutocompleteTrigger.query(inLine: recent, lineStart: start, position: start == 0 ? .first : .later),
            !view.isInCode(at: query.range.location) else { return nil }
        if query.kind == .command, view.paragraphBlock(at: 0) != nil { return nil }
        return query
    }
}
