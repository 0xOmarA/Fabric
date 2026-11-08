/// A JSON object as an ordered list of members with byte-exact keys (backbone 8.1, 8.3).
///
/// Order is kept so a received object re-encodes in its original order, and duplicate keys survive
/// materialisation (lookups return the last occurrence, like most JSON readers). Content types keep their
/// unmodelled keys in a `JSONObject` named `extensions`, so editing and forwarding never drop data.
package struct JSONObject: Sendable, Hashable {
    /// The members in order.
    package private(set) var members: [Member]

    /// An object with these members.
    package init(members: [Member] = []) {
        self.members = members
    }

    /// The value of the last member named `key`; setting replaces it in place or appends a member,
    /// and setting `nil` removes every member with that key.
    package subscript(key: JSONKey) -> JSONValue? {
        get {
            members.last { $0.key == key }?.value
        }
        set {
            guard let newValue else {
                members.removeAll { $0.key == key }
                return
            }
            guard let position = members.lastIndex(where: { $0.key == key }) else {
                members.append(Member(key: key, value: newValue))
                return
            }
            members[position] = Member(key: key, value: newValue)
        }
    }

    /// The keys in order, duplicates included.
    package var keys: [JSONKey] { members.map(\.key) }

    /// One member.
    package struct Member: Sendable, Hashable {
        /// The key.
        package let key: JSONKey
        /// The value.
        package let value: JSONValue

        /// A member.
        package init(key: JSONKey, value: JSONValue) {
            self.key = key
            self.value = value
        }
    }
}

/// Literal syntax for building outgoing objects, keys in the literal's order (agent access builds its results so).
extension JSONObject: ExpressibleByDictionaryLiteral {
    /// An object whose members keep the literal's order.
    package init(dictionaryLiteral elements: (JSONKey, JSONValue)...) {
        self.init(members: elements.map { Member(key: $0.0, value: $0.1) })
    }
}
