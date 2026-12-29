package import FabricCore
package import FabricSearch
internal import Foundation

extension LocalPerson {
    /// The same account can be named differently in different rooms. Prefer
    /// a name that explains this match, preserving the directory's order for ties.
    nonisolated func displayName(matching text: String) -> String? {
        let first = displayNames.first?.revealForDisplay()
        guard displayNames.count > 1 else { return first }
        let terms = SearchPanelRules.fold(text).split(whereSeparator: \.isWhitespace)
        for candidate in displayNames {
            let name = candidate.revealForDisplay()
            let folded = SearchPanelRules.fold(name)
            if terms.allSatisfy({ folded.contains($0) }) { return name }
        }
        return first
    }

    nonisolated func searchPerson(matching text: String) -> SearchPerson {
        SearchPerson(user: user, name: displayName(matching: text) ?? user.rawValue)
    }
}

/// Where search finds people for a typed name (the owner's report of 2026-11-18: someone on his server he never wrote
/// to did not appear): the people this Mac knows, from the local people directory, at once and without a request; and
/// the people of the account's own homeserver, from its user directory (`POST /user_directory/search`, to that server
/// only). The suggestions panel and the results page's People kind read the same source.
///
/// ```swift
/// let source = AccountSearchPeople(directory: searches.directory, server: searches.profiles)
/// let known = await source.known(matching: "ava")          // no request
/// let found = await source.directory(matching: "ava")      // one request to the account's homeserver
/// ```
nonisolated package protocol SearchPeopleSource: Sendable {
    /// The people this Mac knows whose names or user IDs match `text`, the directory's best first; no request.
    func known(matching text: String) async -> [SearchPerson]
    /// The people of the account's homeserver's user directory matching `text`; nil when it could not be asked (a guest,
    /// a failed request), which leaves the known people alone.
    func directory(matching text: String) async -> [SearchPerson]?
}

/// The account's people: its local people directory, and its homeserver's user directory unless the account may not
/// ask it (a guest: `/user_directory/search` is not on the guest list, so `server` is nil and nothing is asked).
nonisolated package struct AccountSearchPeople: SearchPeopleSource {
    /// The most people asked of each.
    package static let limit = 20
    let local: DirectorySearch
    /// The homeserver's user directory, if the account may ask it.
    private let server: (any PeopleDirectorySource)?

    /// The people of `local` and, when given, of `server`.
    package init(directory local: DirectorySearch, server: (any PeopleDirectorySource)?) {
        self.local = local
        self.server = server
    }

    /// The local people matching `text`, named as the matching rooms know them.
    package func known(matching text: String) async -> [SearchPerson] {
        let found = (try? await local.people(matching: UserText(text), limit: Self.limit)) ?? []
        return found.map { $0.searchPerson(matching: text) }
    }

    /// The homeserver's people matching `text`, with the directory's pictures: only those a word of whose name, or of
    /// whose user ID's local part, begins with each typed word (M17, M26). The homeserver matches anywhere in the whole
    /// user ID, its server name included, so on `localhost` every person answered "c" (row H5 on the rebuilt UI,
    /// 2026-11-23).
    package func directory(matching text: String) async -> [SearchPerson]? {
        guard let server else {
            return nil
        }
        let terms = text.split(whereSeparator: \.isWhitespace).map(String.init)
        do throws(PeopleDirectoryFailure) {
            return try await server.searchDirectory(UserText(text), limit: Self.limit)
                .filter { Self.named($0.user, displayName: $0.displayName?.revealForDisplay(), by: terms) }
                .map { SearchPerson(user: $0.user, name: $0.displayName?.revealForDisplay() ?? $0.user.rawValue, photo: $0.photo) }
        } catch {
            return nil
        }
    }

    /// Whether every one of `terms` begins a word of `displayName` or of `user`'s local part, or begins the whole user
    /// ID as typed with its `@`.
    static func named(_ user: UserId, displayName: String?, by terms: [String]) -> Bool {
        let local = String(user.rawValue.dropFirst().prefix { $0 != ":" })
        return terms.allSatisfy { term in
            displayName.map { SearchPanelRules.beginsAWord(of: $0, with: term) } == true
                || SearchPanelRules.beginsAWord(of: local, with: term)
                || user.rawValue.lowercased().hasPrefix(term.lowercased())
        }
    }
}

/// The people listed for the field's text: the known people first, at once; the homeserver's after a pause in typing,
/// asked once for the text that rests and never for each letter; an answer for a text the field no longer holds is
/// never listed. Until the newest text's answer comes, the people listed stay, so the panel does not blink.
///
/// ```swift
/// let lookup = SearchPeopleLookup(source: source, pause: .milliseconds(300)) { try await Task.sleep(for: $0) }
/// lookup.changed = { panel.refresh() }
/// lookup.ask("ava")
/// ```
package final class SearchPeopleLookup {
    /// The most people listed.
    package static let shown = 5
    /// Where people come from.
    private let source: any SearchPeopleSource
    /// How long typing must rest before the homeserver is asked.
    private let pause: Duration
    /// Waits `pause` (the system's sleep in the app, a gate the test opens in tests).
    private let sleep: @Sendable (Duration) async throws -> Void
    /// The asks.
    private let tasks: ModelTasks
    /// The text asked last.
    package private(set) var text = ""
    /// The people listed: the known first, then the homeserver's not already known.
    package private(set) var people: [SearchPerson] = []
    /// The text the published people answer while a new lookup is pending.
    package private(set) var answerText = ""
    /// The texts the homeserver was asked for, in order (tests read that it was never asked per letter).
    package private(set) var directoryAsks: [String] = []
    /// The known people of the text they answer.
    private var known: (text: String, people: [SearchPerson]) = ("", [])
    /// The homeserver's people of the text they answer.
    private var found: (text: String, people: [SearchPerson]) = ("", [])
    /// Called when the published people or their query changed.
    package var changed: () -> Void = {}

    /// A lookup over `source`, asking the homeserver once `pause` passed with no new text.
    package init(source: any SearchPeopleSource, pause: Duration, taskActivity: Activity = .current, sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.source = source
        self.pause = pause
        self.sleep = sleep
        tasks = ModelTasks(taskActivity: taskActivity)
    }

    /// The field holds `text`: its known people are read now, and the homeserver is asked once the typing rests.
    package func ask(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A new text ends the wait and the asks of the one before: the homeserver is asked only for a text that rests.
        tasks.cancelAll()
        self.text = trimmed
        guard !trimmed.isEmpty else {
            clear()
            return
        }
        let source = source
        tasks.spawn { [weak self] in
            let people = await source.known(matching: trimmed)
            self?.knownAnswered(people, for: trimmed)
        }
        let sleep = sleep
        let pause = pause
        tasks.spawn { [weak self] in
            do {
                try await sleep(pause)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.text == trimmed else {
                return
            }
            self.directoryAsks.append(trimmed)
            let people = await source.directory(matching: trimmed)
            self.directoryAnswered(people, for: trimmed)
        }
    }

    /// Nothing is listed and nothing asked waits.
    package func clear() {
        tasks.cancelAll()
        text = ""
        known = ("", [])
        found = ("", [])
        apply()
    }

    /// Returns once every read started has answered (tests).
    package func settled() async {
        await tasks.settled()
    }

    /// Takes the known people of `text`, unless the field moved on.
    private func knownAnswered(_ people: [SearchPerson], for text: String) {
        guard text == self.text else {
            return
        }
        known = (text, people)
        apply()
    }

    /// Takes the homeserver's people of `text`, unless the field moved on; a failed ask leaves the known people.
    private func directoryAnswered(_ people: [SearchPerson]?, for text: String) {
        guard text == self.text, let people else {
            return
        }
        found = (text, people)
        apply()
    }

    /// The people listed: the known ones of the newest text first (a known person takes the directory's picture when the
    /// directory has one), then the directory's not already known; until the newest text's known people come, those
    /// listed stay.
    private func apply() {
        guard known.text == text else {
            return
        }
        let directory = found.text == text ? found.people : []
        let pictures = Dictionary(directory.map { ($0.user, $0.photo) }, uniquingKeysWith: { first, _ in first })
        var listed = known.people.map { person in
            SearchPerson(user: person.user, name: person.name, photo: person.photo ?? pictures[person.user] ?? nil)
        }
        let shown = Set(listed.map(\.user))
        listed += directory.filter { !shown.contains($0.user) }
        let next = Array(listed.prefix(Self.shown))
        guard next != people || text != answerText else {
            return
        }
        people = next
        answerText = text
        changed()
    }
}
