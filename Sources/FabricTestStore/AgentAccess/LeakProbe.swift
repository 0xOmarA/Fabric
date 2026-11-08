package import FabricCore
package import FabricStore

/// The test half of an account-wide read model's registration (agent access 4.10, 17.4, 17.5): how to read what an
/// `AgentReadable` model outputs in terms of rooms, room names, members and counts, so the generic leak test (AA-G22)
/// can run every model the seam vends in a world with hidden encrypted rooms and fail when an output names a hidden
/// room, a hidden room's name or member, or a count that includes one. The conformance beside the model is the other
/// half; the first tool that reads a model declares its probe in that tool's own scenario file, never in the shared
/// kit, and the generated index of 17.5 collects the probes (L38, AA-L8), so AA-T16 fails for a model without one.
///
/// ```swift
/// enum ConversationListingProbe: LeakProbe {
///     static func observe(_ listing: ConversationListing) async throws -> LeakObservation {
///         let rows = try await listing.page(limit: 100)
///         return LeakObservation(rooms: Set(rows.map(\.room)), names: Set(rows.map(\.name)), members: [], counts: ["unread": rows.unread])
///     }
/// }
/// ```
package protocol LeakProbe: Sendable {
    /// The read model the probe reads.
    associatedtype Model: AgentReadable

    /// Everything `model`'s outputs name, read through the model as a tool would.
    static func observe(_ model: Model) async throws -> LeakObservation

    /// Everything `model`'s outputs name when it is asked `questions` (the leak world's people and names, hidden ones
    /// among them), for a model whose reads take a person or a name (`DirectChatChoices.choice(with:)`); by default what
    /// `observe(_:)` reads.
    static func observe(_ model: Model, asking questions: LeakQuestions) async throws -> LeakObservation
}

extension LeakProbe {
    /// What `observe(_:)` reads: the model takes no question.
    package static func observe(_ model: Model, asking questions: LeakQuestions) async throws -> LeakObservation {
        try await observe(model)
    }
}

/// What the leak world asks a read model that reads by person or by name (agent access 4.10): every person and display
/// name it holds, visible and hidden alike, so a probe asks about exactly those a hidden room could give away.
package struct LeakQuestions: Sendable, Equatable {
    /// The people.
    package let people: Set<UserId>
    /// The display names.
    package let names: Set<String>

    /// Questions from their parts.
    package init(people: Set<UserId>, names: Set<String>) {
        self.people = people
        self.names = names
    }

    /// No question.
    package static let none = LeakQuestions(people: [], names: [])
}

/// What a read model's outputs named (agent access 4.10).
package struct LeakObservation: Sendable, Equatable {
    /// The rooms named.
    package let rooms: Set<RoomId>
    /// The room names shown.
    package let names: Set<String>
    /// The members named.
    package let members: Set<UserId>
    /// Each count by its name.
    package let counts: [String: Int64]

    /// An observation from its parts.
    package init(rooms: Set<RoomId>, names: Set<String>, members: Set<UserId>, counts: [String: Int64]) {
        self.rooms = rooms
        self.names = names
        self.members = members
        self.counts = counts
    }
}

/// What the leak world hid from the grant (agent access 4.10): its encrypted rooms, their names and their members who
/// are in no visible room, and each count as it reads with only the visible rooms counted.
package struct HiddenWorld: Sendable, Equatable {
    /// The hidden rooms.
    package let rooms: Set<RoomId>
    /// Their names.
    package let names: Set<String>
    /// Their members who share no visible room with the account.
    package let members: Set<UserId>
    /// Each count with only the visible rooms counted; a count the world does not name is not checked.
    package let visibleCounts: [String: Int64]

    /// A hidden world from its parts.
    package init(rooms: Set<RoomId>, names: Set<String>, members: Set<UserId>, visibleCounts: [String: Int64]) {
        self.rooms = rooms
        self.names = names
        self.members = members
        self.visibleCounts = visibleCounts
    }

    /// Every leak `observation` shows, in a fixed order: hidden rooms, names and members it named, and counts that
    /// differ from the visible-only count.
    package func leaks(in observation: LeakObservation) -> [Leak] {
        let rooms = observation.rooms.intersection(self.rooms).map { Leak.room($0.rawValue) }
        let names = observation.names.intersection(self.names).map { Leak.name($0) }
        let members = observation.members.intersection(self.members).map { Leak.member($0.rawValue) }
        let counts = visibleCounts.compactMap { name, visible -> Leak? in
            guard let observed = observation.counts[name], observed != visible else {
                return nil
            }
            return .count(name: name, observed: observed, visible: visible)
        }
        return rooms.sorted() + names.sorted() + members.sorted() + counts.sorted()
    }
}

/// One way an output named what the grant hides.
package enum Leak: Sendable, Hashable, Comparable {
    /// A hidden room's ID.
    case room(String)
    /// A hidden room's name.
    case name(String)
    /// A member only a hidden room shares.
    case member(String)
    /// A count that includes a hidden room.
    case count(name: String, observed: Int64, visible: Int64)
}
