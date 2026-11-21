import FabricCore
import FabricSearch
import FabricTestSearchQuality
import Foundation

/// One conversation of the corpus as the resolver reads it.
struct CorpusConversation: Sendable {
    /// Its room ID.
    let room: RoomId
    /// Its name.
    let name: String
    /// Its members' handles.
    let members: Set<String>
    /// Whether it is a direct conversation.
    let direct: Bool
}

/// One person of the corpus as the resolver reads them.
struct CorpusPerson: Sendable {
    /// Their user ID.
    let user: UserId
    /// Their display name.
    let name: String
}

/// The corpus's people, conversations and messages as the query language and the builder ask for them.
struct CorpusDirectory: SearchValueResolver {
    /// The server every corpus identifier names: the corpus's own (`Person.userID`), so the ID a pill is written with
    /// is the ID the query language resolves the person to.
    static let server = "fabric.example"

    /// The people, by handle.
    let people: [String: CorpusPerson]
    /// The viewer.
    let viewer: CorpusPerson
    /// The conversations.
    let conversations: [CorpusConversation]
    /// The directory of `corpus`.
    init(_ corpus: Corpus, rooms: [ConversationID: RoomId]) {
        var people: [String: CorpusPerson] = [:]
        for person in corpus.people {
            people[person.handle] = CorpusPerson(user: Self.user(person), name: person.displayName)
        }
        self.people = people
        viewer = CorpusPerson(user: Self.user(corpus.viewer), name: corpus.viewer.displayName)
        conversations = corpus.conversations.map { conversation in
            CorpusConversation(
                room: rooms[conversation.id] ?? Self.room(conversation.id), name: conversation.name, members: Set(conversation.members.map { corpus.person($0).handle }),
                direct: conversation.kind == .direct)
        }
    }

    /// The user ID of `person`.
    static func user(_ person: Person) -> UserId {
        guard let id = try? UserId("@\(person.handle):\(server)") else {
            preconditionFailure("corpus handles are valid user IDs: \(person.handle)")
        }
        return id
    }

    /// The room ID of conversation `id`.
    static func room(_ id: ConversationID) -> RoomId {
        guard let room = try? RoomId("!c\(id.index):\(server)") else {
            preconditionFailure("corpus conversations are valid room IDs: \(id.index)")
        }
        return room
    }

    func resolve(person value: PersonValue) async -> PersonResolution {
        switch value {
        case .me:
            return .person(ResolvedPerson(userID: viewer.user, displayName: viewer.name))
        case .userID(let text):
            return Self.handle(of: text).flatMap { people[$0] }.map { .person(ResolvedPerson(userID: $0.user, displayName: $0.name)) } ?? .notFound
        case .localpart(let handle):
            let bare = handle.hasPrefix("@") ? String(handle.dropFirst()) : handle
            return people[bare].map { .person(ResolvedPerson(userID: $0.user, displayName: $0.name)) } ?? .notFound
        case .name(let name):
            let found = people.values.filter { $0.name.lowercased() == name.lowercased() }.map { ResolvedPerson(userID: $0.user, displayName: $0.name) }
            guard let only = found.first else {
                return .notFound
            }
            return found.count == 1 ? .person(only) : .ambiguous(found)
        }
    }

    func resolve(conversation value: ConversationValue) async -> ConversationResolution {
        let found: [CorpusConversation]
        switch value {
        case .alias(let alias), .name(let alias):
            let bare = alias.trimmingCharacters(in: CharacterSet(charactersIn: "#")).split(separator: ":").first.map(String.init) ?? ""
            found = conversations.filter { $0.name.lowercased() == bare.lowercased() }
        case .roomID(let text):
            found = conversations.filter { $0.room.rawValue == text }
        case .direct(let person):
            guard case .person(let resolved) = await resolve(person: person), let handle = Self.handle(of: resolved.userID.rawValue) else {
                return .notFound
            }
            found = conversations.filter { $0.direct && $0.members.contains(handle) }
        }
        return found.isEmpty ? .notFound : .conversations(found.map { ResolvedConversation(roomID: $0.room, name: $0.name) })
    }

    /// The handle of a user ID's text (`@handle:server`).
    private static func handle(of userID: String) -> String? {
        userID.dropFirst().split(separator: ":").first.map(String.init)
    }
}
