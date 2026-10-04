package import FabricCore
package import FabricWork

/// One call as the account names it: the room it was placed in and its `call_id` (ES 1.6.3).
///
/// Calls are placed to rooms, so a `call_id` alone is not unique across rooms; every record, session and
/// signalling lane (`LaneKey.call(room, call)`, backbone 4.3) is keyed by both.
///
/// ```swift
/// let key = CallKey(room: room, call: try CallID("c1"))
/// let lane = key.lane
/// ```
package struct CallKey: Sendable, Hashable, Comparable {
    /// The room the invite was sent to.
    package let room: RoomId
    /// The call's opaque ID, compared by bytes.
    package let call: CallID

    /// A key for `call` in `room`.
    package init(room: RoomId, call: CallID) {
        self.room = room
        self.call = call
    }

    /// The serial lane that keeps this call's signalling in order and never behind a parked room message.
    package var lane: LaneKey { .call(room, call) }

    /// Orders by room, then call ID, both by bytes, so lists of calls have one stable order.
    package static func < (lhs: CallKey, rhs: CallKey) -> Bool {
        lhs.room == rhs.room ? lhs.call < rhs.call : lhs.room < rhs.room
    }
}

/// A `party_id`: the identifier one client generates for itself for the duration of one call (spec "Party
/// Identifiers").
///
/// Parties are the tuple of user and party ID, because a user may answer from several devices and may even
/// call themselves. Received party IDs follow the opaque identifier rules Fabric applies to call IDs (non-empty,
/// no NUL, compared by bytes); generated ones are eight random letters and digits, as the spec recommends.
///
/// ```swift
/// let own = CallPartyID.random()
/// let theirs = try CallPartyID("ABCDefgh")
/// ```
package struct CallPartyID: Sendable, Hashable {
    /// The party ID text exactly as received or generated.
    package let rawValue: String

    /// Validates a received party ID.
    package init(_ rawValue: String) throws(CallIdentifierError) {
        guard !rawValue.isEmpty, !rawValue.utf8.contains(0) else {
            throw .invalidPartyID
        }
        self.rawValue = rawValue
    }

    /// Eight random letters and digits from `generator` (spec recommendation for collision resistance).
    package static func random(using generator: inout some RandomNumberGenerator) -> CallPartyID {
        CallPartyID(generated: CallIdentifiers.randomAlphanumerics(count: 8, using: &generator))
    }

    /// Eight random letters and digits from the system generator.
    package static func random() -> CallPartyID {
        var generator = SystemRandomNumberGenerator()
        return random(using: &generator)
    }

    /// Byte equality, as for every Matrix identifier.
    package static func == (lhs: CallPartyID, rhs: CallPartyID) -> Bool {
        lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
    }

    /// Hashes the bytes, consistent with byte equality.
    package func hash(into hasher: inout Hasher) {
        rawValue.utf8.forEach { hasher.combine($0) }
    }

    /// Wraps generated text, which is valid by construction.
    private init(generated: String) {
        rawValue = generated
    }
}

/// One side of a call: a user and, from version 1 on, the party that user's client chose.
///
/// The party is absent only when the event that named the side had no `party_id` (version 0 events).
package struct CallParty: Sendable, Hashable {
    /// The user.
    package let user: UserId
    /// The party ID; absent from version 0 events.
    package let party: CallPartyID?

    /// A party.
    package init(user: UserId, party: CallPartyID?) {
        self.user = user
        self.party = party
    }

    /// Whether `other` is this exact party: the same user and the same party ID. A side without a party ID
    /// (version 0) matches only by user, because version 0 has no other way to tell devices apart.
    package func isSameParty(as other: CallParty) -> Bool {
        guard user == other.user else {
            return false
        }
        return switch (party, other.party) {
        case (.some(let mine), .some(let theirs)): mine == theirs
        case (.none, _), (_, .none): true
        }
    }
}

/// Generation of the random identifiers a call needs.
enum CallIdentifiers {
    /// The characters generated identifiers use: ASCII letters and digits, valid in every opaque grammar.
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")

    /// `count` random letters and digits.
    static func randomAlphanumerics(count: Int, using generator: inout some RandomNumberGenerator) -> String {
        String((0..<count).compactMap { _ in alphabet.randomElement(using: &generator) })
    }

    /// A new random call ID of 24 letters and digits.
    static func randomCallID(using generator: inout some RandomNumberGenerator) throws(CallIdentifierError) -> CallID {
        do {
            return try CallID(randomAlphanumerics(count: 24, using: &generator))
        } catch {
            throw .invalidCallID
        }
    }
}

/// Why a call identifier was refused.
package enum CallIdentifierError: Error, Sendable, Equatable {
    /// A party ID was empty or held a NUL character.
    case invalidPartyID
    /// A generated call ID failed the opaque identifier rules (a Fabric bug).
    case invalidCallID
}
