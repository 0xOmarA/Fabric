package import FabricJSON
package import FabricProtocol

/// What secret storage's account data says (EI 1.25, 1.26): the default-key pointer, the key descriptions it
/// and the secrets refer to, and the `encrypted` maps of the secrets Fabric holds.
///
/// Read leniently per document and per entry, exactly as a merge reads a base (DC 13.2): one malformed entry
/// is that entry's `undecodable`, never a reason to drop its neighbours, so the verdict and the recovery check
/// see every key ID that exists on the server. Built from the synced copies in a reader snapshot
/// (`SecretStorageReading`) or from copies an operation fetched.
///
/// ```swift
/// let contents = SecretStorageContents(defaultKey: pointer, descriptions: described, secrets: maps)
/// if case .key(let id) = contents.defaultKey { ... }
/// ```
package struct SecretStorageContents: Sendable, Equatable {
    /// What the default-key pointer names.
    package let defaultKey: DefaultKeyRead
    /// The key descriptions that were looked up, by key ID.
    package let descriptions: [SecretStorageKeyId: KeyDescriptionRead]
    /// The `encrypted` map of each held secret (`SecretName.held`); a secret without a document has none.
    package let secrets: [SecretName: SecretEntries]

    /// Contents from their parts.
    package init(defaultKey: DefaultKeyRead, descriptions: [SecretStorageKeyId: KeyDescriptionRead], secrets: [SecretName: SecretEntries]) {
        self.defaultKey = defaultKey
        self.descriptions = descriptions
        self.secrets = secrets
    }

    /// The entries of `secret`, empty when it has no document.
    package func entries(of secret: SecretName) -> SecretEntries {
        secrets[secret] ?? SecretEntries(entries: [:])
    }

    /// Every key ID the default pointer or a held secret names, which are the descriptions worth reading.
    package var referencedKeyIds: Set<SecretStorageKeyId> {
        var ids = Set(secrets.values.flatMap { $0.entries.keys })
        if case .key(let id) = defaultKey {
            ids.insert(id)
        }
        return ids
    }
}

/// The default-key pointer as read.
package enum DefaultKeyRead: Sendable, Equatable {
    /// Absent, `{}`, or without `key`: recovery is not set up.
    case none
    /// It names this key.
    case key(SecretStorageKeyId)
    /// `key` is present but not a valid key ID.
    case undecodable

    /// Reads a pointer's content; `nil` content is an absent document.
    package init(content: JSONObject?) {
        guard let content, let member = content["key"] else {
            self = .none
            return
        }
        guard case .string(let text) = member, let id = try? SecretStorageKeyId(text) else {
            self = .undecodable
            return
        }
        self = .key(id)
    }
}

/// One key description as read.
package enum KeyDescriptionRead: Sendable, Equatable {
    /// A description of the spec's algorithm.
    case described(SecretStorageKeyDescription)
    /// Absent or `{}` (a cleared key, EI 1.28 compensation).
    case absent
    /// Present but not a description Fabric can use (unknown algorithm, wrong member types).
    case undecodable

    /// Reads a description's content; `nil` content is an absent document.
    package init(content: JSONObject?) {
        guard let content, !content.members.isEmpty else {
            self = .absent
            return
        }
        guard let document = try? JSONDocument.parse(JSONValue.object(content).encoded()),
            let description = try? SecretStorageKeyDescription(json: document.root), description.algorithm == .aesHmacSha2V1
        else {
            self = .undecodable
            return
        }
        self = .described(description)
    }
}

/// One secret's `encrypted` map, entry by entry.
package struct SecretEntries: Sendable, Equatable {
    /// The entries by key ID.
    package let entries: [SecretStorageKeyId: SecretEntryRead]

    /// Entries from their parts.
    package init(entries: [SecretStorageKeyId: SecretEntryRead]) {
        self.entries = entries
    }

    /// Reads a secret document's content; `nil` content (an absent document) or a missing `encrypted` map has
    /// no entries, and a non-object map keeps none either (the merge waits for the user on such a document).
    package init(content: JSONObject?) {
        guard case .some(.object(let map)) = content?["encrypted"] else {
            entries = [:]
            return
        }
        var read: [SecretStorageKeyId: SecretEntryRead] = [:]
        for member in map.members {
            guard let id = try? SecretStorageKeyId(member.key.rawValue) else {
                continue
            }
            read[id] = SecretEntryRead(id: id, value: member.value)
        }
        entries = read
    }

    /// The key IDs with an entry, in byte order.
    package var keyIds: [SecretStorageKeyId] {
        entries.keys.sorted()
    }

    /// Whether there is an entry under `id`.
    package func contains(_ id: SecretStorageKeyId) -> Bool {
        entries[id] != nil
    }
}

/// One entry of an `encrypted` map.
package enum SecretEntryRead: Sendable, Equatable {
    /// A well-formed copy.
    case copy(EncryptedSecret)
    /// An entry without the three string members.
    case undecodable

    /// Reads the entry stored under `id`.
    init(id: SecretStorageKeyId, value: JSONValue) {
        guard let document = try? JSONDocument.parse(value.encoded()),
            let copy = try? EncryptedSecret(keyId: id.rawValue, json: document.root)
        else {
            self = .undecodable
            return
        }
        self = .copy(copy)
    }
}
