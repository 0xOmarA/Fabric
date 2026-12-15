package import FabricCore
package import FabricStore
internal import Foundation

/// People search that never depends on the server alone (DC 14.6, SEARCH-06): local members first, then the
/// server's user directory (`POST /user_directory/search`), merged by user ID and labelled; a query that is a
/// syntactically valid user ID always yields that user, through `GET /profile/{userId}` when the user is not
/// local.
///
/// The server calls go through `PeopleDirectorySource`, which the account runtime implements over FabricAPI. A
/// failed server call leaves the local results and reports the failure once (SEARCH-10). Damage of the local
/// people tables is reported to the directory's damage sink by `DirectorySearch` and rethrown.
///
/// ```swift
/// let result = await PeopleSearch(directory: DirectorySearch(readers: readers, damage: sink), server: source).people(matching: text)
/// ```
package struct PeopleSearch: Sendable {
    /// The most people asked of each source.
    package static let limit = 20

    /// The local directory.
    private let directory: DirectorySearch
    /// The server side.
    private let server: any PeopleDirectorySource
    /// Which local people may be listed as the account's own.
    private let contacts: PeopleContacts

    /// A search over the local directory and the server, every local person listed.
    package init(directory: DirectorySearch, server: any PeopleDirectorySource) {
        self.init(directory: directory, server: server, contacts: .everyone)
    }

    /// A search over the local directory and the server, listing as the account's own only the local people `contacts`
    /// keeps (a program's grant: agent access 4.10); the server's answers are listed whatever it says.
    package init(directory: DirectorySearch, server: any PeopleDirectorySource, contacts: PeopleContacts) {
        self.directory = directory
        self.server = server
        self.contacts = contacts
    }

    /// The merged people for `text`.
    package func people(matching text: UserText) async throws(StoreFailure) -> PeopleSearchResult {
        try await people(matching: text, showingLocal: { _ in })
    }

    /// Gives the picker its contact-filtered rows before waiting on either server request.
    /// The final answer still merges directory photos and typed IDs by user ID.
    package func people(
        matching text: UserText, showingLocal: @Sendable ([PersonResult]) async -> Void
    ) async throws(StoreFailure) -> PeopleSearchResult {
        let found = try await directory.people(matching: text, limit: Self.limit)
        let kept = try await contacts.among(found.map(\.user))
        let local = found.filter { kept.contains($0.user) }
        var merged = local.map { PersonResult(user: $0.user, displayName: $0.displayNames.first, source: .local) }
        if !merged.isEmpty { await showingLocal(merged) }
        guard !Task.isCancelled else { return PeopleSearchResult(people: merged, serverFailure: .cancelled) }
        var failure: PeopleDirectoryFailure?
        do throws(PeopleDirectoryFailure) {
            for person in try await server.searchDirectory(text, limit: Self.limit) {
                Self.add(person.user, displayName: person.displayName, photo: person.photo, source: .directory, into: &merged)
            }
        } catch {
            failure = error
        }
        let typed = text.searchCharacters.trimmingCharacters(in: .whitespaces)
        if !Task.isCancelled, let user = try? UserId(typed), !merged.contains(where: { $0.user == user }) {
            switch await server.profile(of: user) {
            case .found(let displayName):
                merged.append(PersonResult(user: user, displayName: displayName, source: .profile))
            case .notFound, .failed, .cancelled:
                merged.append(PersonResult(user: user, displayName: nil, source: .profile))
            }
        }
        return PeopleSearchResult(people: merged, serverFailure: failure)
    }

    /// Adds a server person unless the user is already listed; a local person the directory also returned is
    /// labelled as found by both, with the directory's picture.
    private static func add(_ user: UserId, displayName: UserText?, photo: MxcUri?, source: PersonSource, into merged: inout [PersonResult]) {
        if let index = merged.firstIndex(where: { $0.user == user }) {
            let existing = merged[index]
            if existing.source == .local {
                merged[index] = PersonResult(user: user, displayName: existing.displayName ?? displayName, source: .localAndDirectory, photo: existing.photo ?? photo)
            }
            return
        }
        merged.append(PersonResult(user: user, displayName: displayName, source: source, photo: photo))
    }
}

/// Which of the local directory's people a search may list as the account's own (agent access 4.10): every one for
/// the window and a grant that hides nothing, only those sharing a conversation the grant shows for a program
/// (`SharedPeople`).
package struct PeopleContacts: Sendable {
    /// Those of the people given who may be listed.
    package let among: @Sendable ([UserId]) async throws(StoreFailure) -> Set<UserId>

    /// The contacts `among` keeps.
    package init(among: @escaping @Sendable ([UserId]) async throws(StoreFailure) -> Set<UserId>) {
        self.among = among
    }

    /// Every local person.
    package static let everyone = PeopleContacts { people in Set(people) }
}

/// The merged people and the server failure to show once, if any.
package struct PeopleSearchResult: Sendable, Equatable {
    /// Local people first, then directory people, then a profile lookup's user.
    package let people: [PersonResult]
    /// Why the directory search failed, when it did.
    package let serverFailure: PeopleDirectoryFailure?

    /// A result of its parts (the people search, and test doubles of the forms that show it).
    package init(people: [PersonResult], serverFailure: PeopleDirectoryFailure?) {
        self.people = people
        self.serverFailure = serverFailure
    }
}

/// One person of a people search.
package struct PersonResult: Sendable, Equatable {
    /// The user.
    package let user: UserId
    /// A display name, when one is known.
    package let displayName: UserText?
    /// Where the person was found.
    package let source: PersonSource
    /// The picture the server's directory names for the person (`avatar_url`), nil when it names none.
    package let photo: MxcUri?

    /// A person of its parts (the people search, and test doubles of the forms that show it).
    package init(user: UserId, displayName: UserText?, source: PersonSource, photo: MxcUri? = nil) {
        self.user = user
        self.displayName = displayName
        self.source = source
        self.photo = photo
    }
}

/// Where a person was found.
package enum PersonSource: Sendable, Equatable {
    /// The local people directory.
    case local
    /// The server's user directory.
    case directory
    /// Both.
    case localAndDirectory
    /// A profile lookup of a typed user ID.
    case profile
}

/// One person the server's user directory returned.
package struct DirectoryPerson: Sendable, Equatable {
    /// The user.
    package let user: UserId
    /// The display name, when the server has one.
    package let displayName: UserText?
    /// The picture, when the server names one (`avatar_url`).
    package let photo: MxcUri?

    /// A directory person.
    package init(user: UserId, displayName: UserText?, photo: MxcUri? = nil) {
        self.user = user
        self.displayName = displayName
        self.photo = photo
    }
}

/// What a profile lookup found.
package enum ProfileLookup: Sendable, Equatable {
    /// The user exists; their display name, when set.
    case found(UserText?)
    /// The server knows no such user.
    case notFound
    /// The lookup failed.
    case failed(FailureClass)
    /// The lookup was cancelled before it ended (a newer query replaced it); no failure class applies, since a
    /// cancellation is never retried or reported (BB 5.1).
    case cancelled
}

/// Why the user directory search failed.
package enum PeopleDirectoryFailure: Error, Sendable, Equatable {
    /// The request failed with this failure class.
    case failed(FailureClass)
    /// The request was cancelled before it ended (a newer query replaced it); the caller drops this result.
    case cancelled
}

/// The server side of people search (implemented by the account runtime over FabricAPI).
package protocol PeopleDirectorySource: Sendable {
    /// `POST /user_directory/search`.
    func searchDirectory(_ term: UserText, limit: Int) async throws(PeopleDirectoryFailure) -> [DirectoryPerson]
    /// `GET /profile/{userId}`.
    func profile(of user: UserId) async -> ProfileLookup
}
