package import FabricCore
internal import FabricJSON
package import FabricStore

/// One account's entry in the grant anchor (agent access 4.3): the MAC of its grant set as last written (`current`)
/// and the MAC of the set the app is about to write (`next`). A crash between the app's steps leaves the rows equal
/// to one of the two, and both are accepted.
package struct GrantAnchorEntry: Sendable, Hashable {
    /// The set as last written; `nil` before the account's first grant write finished.
    package let current: AccessMAC?
    /// The set being written; `nil` once promoted.
    package let next: AccessMAC?

    /// An entry.
    package init(current: AccessMAC?, next: AccessMAC?) {
        self.current = current
        self.next = next
    }

    /// The MACs a grant set may match.
    package var accepted: [AccessMAC] {
        [current, next].compactMap(\.self)
    }
}

/// What the grant anchor item holds (agent access 4.3).
package enum GrantAnchorContents: Sendable, Hashable {
    /// The item does not exist.
    case missing
    /// The item exists with these entries; an account with no entry has none.
    case present([AccountKey: GrantAnchorEntry])
    /// The item exists but its value is not a list of entries (another process wrote it): every entry fails.
    case unreadable
}

/// Why the anchor could not be read or written. The agent refuses every grant while it cannot read the anchor (4.3:
/// missing never means "first run, accept"); the app's writer stops before it writes a row.
package enum GrantAnchorFailure: Error, Sendable, Hashable {
    /// The Keychain answered a status other than success or not-found.
    case keychain(code: Int32)
    /// The Keychain cannot be used without the user now (locked, no session).
    case unavailable
}

/// The agent's reader of the Keychain item `agent-access.grant-anchor` (agent access 4.3). A protocol so the framework
/// tests and the fixture host read an anchor without the login Keychain; FabricPlatform's `KeychainGrantAnchor`
/// implements it over EI's Keychain backend.
package protocol GrantAnchorReading: Sendable {
    /// The item's contents.
    func contents() async throws(GrantAnchorFailure) -> GrantAnchorContents
}

/// The app's writer of the anchor item (agent access 4.3): only `AccessGrantWriter` calls it, in the order next, rows,
/// current.
package protocol GrantAnchorWriting: GrantAnchorReading {
    /// Stores `next` as `account`'s next entry, keeping its current one.
    func stage(_ next: AccessMAC, for account: AccountKey) async throws(GrantAnchorFailure)
    /// Promotes `account`'s next entry to current; an entry with no next is left as it is.
    func promote(_ account: AccountKey) async throws(GrantAnchorFailure)
    /// Removes `account`'s entry (its grant set became empty).
    func remove(_ account: AccountKey) async throws(GrantAnchorFailure)
    /// Deletes the item (Forget All Apps, with no grant row left).
    func deleteAll() async throws(GrantAnchorFailure)
}

/// The anchor item's value: `{"<account key>": {"current": "<hex>", "next": "<hex>"}}` (agent access 4.3). Both roles
/// read and write it through this one codec.
package enum GrantAnchorCodec {
    /// Decodes the stored bytes; anything that is not a list of entries of 32-byte MACs is `unreadable`.
    package static func decode(_ bytes: [UInt8]) -> GrantAnchorContents {
        guard let document = try? JSONDocument.parse(bytes), document.root.kind == .object, let members = try? document.root.members() else {
            return .unreadable
        }
        var entries: [AccountKey: GrantAnchorEntry] = [:]
        for member in members {
            guard member.value.kind == .object, let account = try? AccountKey(member.key.rawValue),
                case .read(let current) = mac(in: member.value, at: "current"), case .read(let next) = mac(in: member.value, at: "next")
            else {
                return .unreadable
            }
            entries[account] = GrantAnchorEntry(current: current, next: next)
        }
        return .present(entries)
    }

    /// The stored bytes of `entries`.
    package static func encode(_ entries: [AccountKey: GrantAnchorEntry]) -> [UInt8] {
        var object = JSONObject()
        for (account, entry) in entries {
            var member = JSONObject()
            if let current = entry.current {
                member["current"] = .string(GrantHex.text(current.bytes))
            }
            if let next = entry.next {
                member["next"] = .string(GrantHex.text(next.bytes))
            }
            object[JSONKey(account.rawValue)] = .object(member)
        }
        return JSONValue.object(object).encoded()
    }

    /// The MAC at `key` of `view`.
    private static func mac(in view: JSONView, at key: JSONKey) -> StoredMAC {
        guard let member = view[key] else {
            return .read(nil)
        }
        guard let text = try? member.string(), let bytes = GrantHex.bytes(of: text), let mac = try? AccessMAC(bytes: bytes) else {
            return .malformed
        }
        return .read(mac)
    }
}

/// One stored MAC member of an anchor entry.
private enum StoredMAC {
    /// Absent (`nil`) or 32 bytes of hex.
    case read(AccessMAC?)
    /// Present but not a MAC.
    case malformed
}

/// The anchor MAC of one account's grant set (agent access 4.3): HMAC-SHA256 under the account's anchor key over the
/// sorted list of `(client_key, account_key, generation)` of its grant rows, one per line.
package enum GrantSetDigest {
    /// The canonical message of `rows`, which must all be of one account.
    static func message(of rows: [StoredGrantRow]) -> [UInt8] {
        Array(rows.map(\.anchorEntry).sorted().joined(separator: "\n").utf8)
    }

    /// The anchor MAC of `rows` under `keys`.
    package static func mac(of rows: [StoredGrantRow], keys: AccessKeyring) throws(StoreFailure) -> AccessMAC {
        try keys.mac(.grantAnchor, over: message(of: rows))
    }

    /// Whether `entry` authenticates `rows` under `keys`.
    package static func authenticates(_ rows: [StoredGrantRow], entry: GrantAnchorEntry, keys: AccessKeyring) throws(StoreFailure) -> Bool {
        let message = message(of: rows)
        for accepted in entry.accepted where try keys.verifies(accepted, .grantAnchor, over: message) {
            return true
        }
        return false
    }
}

/// Lower-case hex for agent access's stored MACs and keys.
package enum GrantHex {
    /// The hex text of `bytes`.
    package static func text(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef")
        return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }

    /// The bytes of lower-case hex `text`, or `nil` for anything else.
    package static func bytes(of text: String) -> [UInt8]? {
        let digits = Array(text.utf8)
        guard digits.count % 2 == 0 else {
            return nil
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(digits.count / 2)
        var index = 0
        while index < digits.count {
            guard let high = value(of: digits[index]), let low = value(of: digits[index + 1]) else {
                return nil
            }
            bytes.append(high << 4 | low)
            index += 2
        }
        return bytes
    }

    /// The value of one lower-case hex digit.
    private static func value(of digit: UInt8) -> UInt8? {
        switch digit {
        case 0x30...0x39: digit - 0x30
        case 0x61...0x66: digit - 0x61 + 10
        default: nil
        }
    }
}
