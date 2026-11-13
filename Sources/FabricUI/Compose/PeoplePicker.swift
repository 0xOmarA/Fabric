internal import AppKit
internal import FabricAPI
internal import FabricCore
internal import FabricSearch

/// Joins a people token field to its suggestions (DESIGN.md 3.17.1): typing searches the people model, the panel under
/// the field shows known people first and then the server's directory, ↑ ↓ move the highlight, Return or Tab adds the
/// highlighted person, and Return with no suggestion turns typed Matrix IDs into chips (a grey chip for text that is
/// not one).
///
/// ```swift
/// let picker = PeoplePicker(box: box, people: model.suggestions, server: "example.org")
/// body.addArrangedSubview(picker.panel)    // under the field; it takes room only while it shows
/// ```
@MainActor
package final class PeoplePicker {
    /// The token field.
    package let field: PeopleTokenField
    /// The suggestions panel.
    package let panel = PeopleSuggestionsView()
    /// The people search, when the form has one.
    private let people: PeopleSuggestionsModel?
    /// The account's server, named while its directory is read.
    private let server: String
    /// Follows the people search.
    private var follower: FormFollower?
    /// Called after the chips change.
    package var onTokensChange: (([PersonToken]) -> Void)?
    /// Whether a typed email address becomes an email chip (the form invites by email), not a grey one.
    package var acceptsEmail: () -> Bool = { false }

    /// A picker over `field`, searching `people` (none: only typed Matrix IDs), naming `server` while its directory is
    /// read; the search's state is applied in the field's constraint passes.
    package init(field: PeopleTokenField, people: PeopleSuggestionsModel?, server: String) {
        self.field = field
        self.people = people
        self.server = server
        panel.isHidden = true
        panel.onChoose = { [weak self] suggestion in self?.choose(suggestion) }
        field.onTextChange = { [weak self] text in self?.typed(text) }
        field.onMoveHighlight = { [weak self] step in
            guard let self, !self.panel.isHidden else {
                return false
            }
            return self.panel.moveHighlight(step)
        }
        field.onChoose = { [weak self] in
            guard let self, !self.panel.isHidden, let current = self.panel.current else {
                return self?.commitTyped() ?? false
            }
            self.choose(current)
            return true
        }
        field.onTokensChange = { [weak self] tokens in self?.onTokensChange?(tokens) }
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
    package convenience init(box: PeopleFieldBox, people: PeopleSuggestionsModel?, server: String) {
        self.init(field: box.tokens, people: people, server: server)
        box.suggestionsShown = !panel.isHidden
        panel.onShownChange = { [weak box] shown in box?.suggestionsShown = shown }
    }

    /// Shows `suggestions` in the panel at once, highlighting `highlighted`, with the searching row when `searching`:
    /// what a person sees while typing.
    package func show(_ suggestions: [PersonSuggestion], highlighted: Int = 0, searching: Bool = false) {
        panel.show(suggestions, highlighted: highlighted, searching: searching ? server : nil)
        panel.isHidden = suggestions.isEmpty && !searching
    }

    /// Draws the people search's state.
    private func show(_ state: PeopleSuggestions) {
        guard !field.text.isEmpty else {
            panel.isHidden = true
            return
        }
        switch state {
        case .none, .unavailable, .timedOut:
            panel.isHidden = true
        case .searching:
            show([], searching: true)
        case .found(let people, _):
            let chosen = Set(field.tokens.compactMap(\.user))
            let list = people.filter { !chosen.contains($0.user) }.map { ($0.user, $0.displayName?.revealForDisplay()) }
            show(PersonSuggestion.list(list))
        }
    }

    /// The typed text changed: search for it.
    private func typed(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            people?.clear()
            panel.isHidden = true
            return
        }
        if trimmed.hasSuffix(",") {
            _ = commitTyped()
            return
        }
        people?.search(trimmed)
    }

    /// Adds `suggestion`'s chip.
    private func choose(_ suggestion: PersonSuggestion) {
        field.add(PersonToken(user: suggestion.user, name: suggestion.name))
        people?.clear()
        panel.isHidden = true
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
