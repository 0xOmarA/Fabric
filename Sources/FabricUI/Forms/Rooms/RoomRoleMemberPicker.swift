package import AppKit
internal import FabricComponents
package import FabricCore

/// The Add Role step chooses one eligible room member through the shared people field and suggestions.
@MainActor
package final class RoomRoleMemberPicker {
    /// The role picker reads one visible page of eligible people.
    nonisolated package static let resultLimit = 8

    /// `name` without the " (user ID)" the room's disambiguation appends for `user`: the picker shows each person's
    /// user ID under their name, so the name is shown without it.
    nonisolated package static func nameWithoutOwnID(_ name: UserText, of user: UserId) -> UserText {
        let shown = name.revealForDisplay()
        let suffix = " (\(user.rawValue))"
        guard shown.hasSuffix(suffix), shown.count > suffix.count else { return name }
        return UserText(String(shown.dropLast(suffix.count)))
    }
    /// The shared picture field used for the one selected member.
    package let field = PeopleFieldBox(placeholder: FormsCopy.findRoleMember)
    /// The form contains the field, selected ID and matched rows.
    package let view: NSStackView
    /// The chosen member, with the name and address that were actually offered.
    package private(set) var member: PersonSuggestion?
    /// A new room-scoped search started by typing or removing the selected member.
    package var search: (String, Int) -> Void = { _, _ in }
    /// Reflects whether Next can advance.
    package var onChange: (Bool) -> Void = { _ in }
    /// Advances after an explicit selection.
    package var onNext: () -> Void = {}
    /// The existing list for browsed or filtered members.
    private let results = PeopleSuggestionsView()
    /// Keeps the chosen Matrix ID visible below its named portrait.
    private let identity = FormKit.label("", font: FormKit.helpFont, ink: .metaText, lines: 2)
    /// The shared source is retained while the form and its suggestions are live.
    private let photos: (any SuggestionPhotos)?
    /// Only the latest read belongs to this picker.
    private var revision = 0

    /// Builds a single-member form from the app's people controls.
    package init(photos: (any SuggestionPhotos)? = nil) {
        self.photos = photos
        view = FormKit.column([field, identity, results], spacing: PeopleSuggestionsView.attachGap)
        FormKit.fillWidth(view)
        identity.isHidden = true
        field.tokens.photos = photos
        results.photos = photos
        results.onShownChange = { [weak self] in self?.field.suggestionsShown = $0 }
        results.onChoose = { [weak self] in self?.choose($0) }
        field.tokens.onTextChange = { [weak self] in self?.reload($0) }
        field.tokens.onMoveHighlight = { [weak self] in
            guard let self, !results.isHidden else { return false }
            return results.moveHighlight($0)
        }
        field.tokens.onChoose = { [weak self] in
            guard let self, !results.isHidden, let match = results.current else { return false }
            choose(match)
            return true
        }
        field.tokens.onReturn = { [weak self] in self?.onNext() }
        field.tokens.onTokensChange = { [weak self] tokens in
            if tokens.isEmpty { self?.reload("") }
        }
    }

    /// Starts by browsing the room's eligible members.
    package func open() { reload("") }

    /// Shows a result only for the search that still owns the field.
    package func show(_ people: [PersonSuggestion]?, revision: Int) {
        guard self.revision == revision, member == nil else { return }
        let notice: String?
        if let people {
            notice = people.isEmpty ? FormsCopy.noEligibleRoleMember : nil
        } else {
            notice = FormsCopy.roleMemberReadFailed
        }
        results.show(people ?? [], notice: notice)
        results.isHidden = false
    }

    /// Releases pictures and invalidates reads from this presentation.
    package func close() {
        revision &+= 1
        results.releasePhotos()
        field.tokens.releasePhotos()
    }

    /// Invalidates the old selection before starting a new search.
    private func reload(_ text: String) {
        member = nil
        field.tokens.setTokens([])
        identity.isHidden = true
        onChange(false)
        revision &+= 1
        results.show([], notice: FormsCopy.readingRoleMembers)
        results.isHidden = false
        search(text, revision)
    }

    /// Selection consumes only a result that is still on screen.
    private func choose(_ person: PersonSuggestion) {
        guard results.suggestions.contains(person) else { return }
        revision &+= 1
        member = person
        field.tokens.text = ""
        field.tokens.input.currentEditor()?.string = ""
        field.tokens.setTokens([PersonToken(user: person.user, name: person.name, photo: person.photo)])
        identity.stringValue = person.user.rawValue
        identity.isHidden = false
        results.show([])
        results.isHidden = true
        onChange(true)
    }
}
