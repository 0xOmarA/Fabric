package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
internal import Foundation

/// A room's published addresses (`m.room.canonical_alias`: `alias` and `alt_aliases`; W12.2, R041, R056), as Room
/// Settings' Address pop-up and Edit Addresses sheet show them.
package struct RoomAddresses: Sendable, Equatable {
    /// The main address, when the room has one.
    package let main: RoomAlias?
    /// The alternative addresses, in the event's order.
    package let alternatives: [RoomAlias]

    /// Addresses of their parts.
    package init(main: RoomAlias?, alternatives: [RoomAlias]) {
        self.main = main
        self.alternatives = alternatives
    }

    /// The addresses of `room` in a snapshot as `user` reads them; a room whose state confirms no
    /// `m.room.canonical_alias` has none.
    package static func read<Store: RoomStateQuerying & ~Copyable>(of room: RoomId, for user: UserId, in store: borrowing Store)
        throws(StoreFailure) -> Knowledge<RoomAddresses>
    {
        let facts = RoomFacts(account: user)
        switch try facts.state("m.room.canonical_alias", of: room, in: store) {
        case .content(let view):
            let content = try? CanonicalAliasContent(json: view)
            return .known(RoomAddresses(main: content?.alias, alternatives: content?.altAliases ?? []))
        case .absent(.confirmed):
            return .known(RoomAddresses(main: nil, alternatives: []))
        case .absent(.unknown(let reason)):
            return .unknown(reason)
        }
    }

    /// The alias `text` names, or why it is refused locally: `#local:server` with a valid server part, as `RoomAlias`
    /// checks it, before any request.
    package static func alias(from text: String) -> Result<RoomAlias, AddressRefusal> {
        do {
            return .success(try RoomAlias(text.trimmingCharacters(in: .whitespaces)))
        } catch {
            return .failure(.invalidAlias)
        }
    }
}

/// Why an address change is refused before anything is queued.
package enum AddressRefusal: Error, Sendable, Equatable {
    /// The text is not a room alias (`#local:server` with a valid server name).
    case invalidAlias
    /// The alias does not resolve to this room (`_index.md`: aliases in the event "should point to the room ID they are
    /// published within"); the server would answer `M_BAD_ALIAS`.
    case notThisRoom(RoomAlias)
    /// The account may not send `m.room.canonical_alias` in the room.
    case denied(CapabilityDenial)
}

/// Server ACL edits as Room Settings' Moderation section makes them (W12.2, W14.10; R059; `server_acls.md`): refused
/// before queueing when the account may not send `m.room.server_acl`, or when the result would no longer permit the
/// account's own server (an empty `allow`, a `deny` matching it, an `allow` that no longer matches it), which would shut
/// the account out of the room for good; the merge refuses the same against the latest copy.
package enum ServerACLEditing {
    /// The guarded edit that applies `patch` to `room`'s ACL, or why it is refused, judged in one snapshot.
    package static func edit(_ patch: ServerACLPatch, in room: RoomId, by user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ServerACLDecision
    {
        let facts = RoomFacts(account: user)
        if let type = try? EventType("m.room.server_acl"), case .denied(let denial) = try facts.capabilities(of: room, in: snapshot).sendState(type, stateKey: "") {
            return .refused(.denied(denial))
        }
        let latest: LatestDocument
        switch try facts.state("m.room.server_acl", of: room, in: snapshot) {
        case .content(let view):
            guard let object = try? JSONObject(json: view) else {
                return .refused(.unreadableACL)
            }
            latest = .present(object)
        case .absent:
            latest = .absent
        }
        let edit = SharedDocumentEdit.serverACL(room, patch, ServerACLGuard(keeping: user.server))
        guard let keyed = try? KeyedDocumentEdit(edit) else {
            return .refused(.unreadableACL)
        }
        if case .preconditionFailed = SharedDocumentMerge.merge(keyed, onto: latest, policy: .waitForUser) {
            return .refused(.wouldShutOutOwnServer(user.server))
        }
        return .edit(edit)
    }
}

/// What a server ACL edit decided.
package enum ServerACLDecision: Sendable, Equatable {
    /// Queue this edit.
    case edit(SharedDocumentEdit)
    /// Nothing is queued, for this reason.
    case refused(ServerACLRefusal)
}

/// Why a server ACL edit is refused before anything is queued.
package enum ServerACLRefusal: Error, Sendable, Equatable {
    /// The account may not send `m.room.server_acl` in the room.
    case denied(CapabilityDenial)
    /// The result would no longer permit this server, the account's own.
    case wouldShutOutOwnServer(ServerName)
    /// The stored ACL could not be read as an object (never the case for a stored, valid event).
    case unreadableACL
}

/// A room's policy server as Room Settings' Moderation section shows it (W12.2; owner decision 2; `policy_servers.md`,
/// `m.room.policy.yaml`): none, or the server named in `via` with its Ed25519 key, in use only while a user of that
/// server has joined the room ("MUST have a joined user in the room").
package enum RoomPolicyServer: Sendable, Equatable {
    /// The room uses no policy server: no event, an emptied one, or one that does not read.
    case none
    /// The room names this server and key.
    case named(PolicyServerNaming)

    /// The policy server of `room` in a snapshot.
    package static func read(of room: RoomId, for user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> Knowledge<RoomPolicyServer>
    {
        let facts = RoomFacts(account: user)
        switch try facts.state("m.room.policy", of: room, in: snapshot) {
        case .content(let view):
            guard let content = try? RoomPolicyContent(json: view), let server = try? ServerName(content.via) else {
                return .known(.none)
            }
            let usage: PolicyServerUsage = try hasJoinedMember(on: server, in: room, facts: facts, in: snapshot) ? .inUse : .notInUse
            return .known(.named(PolicyServerNaming(server: server, ed25519Key: content.publicKeys.ed25519, usage: usage)))
        case .absent(.confirmed):
            return .known(.none)
        case .absent(.unknown(let reason)):
            return .unknown(reason)
        }
    }

    /// Whether a joined member of `room` is on `server`, which a room must have before it may name it.
    package static func hasJoinedMember(on server: ServerName, in room: RoomId, facts: RoomFacts, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> Bool
    {
        try facts.members(of: room, in: snapshot).members.contains { $0.membership == .join && $0.user.server == server }
    }
}

/// The policy server a room names.
package struct PolicyServerNaming: Sendable, Equatable {
    /// The server (`via`).
    package let server: ServerName
    /// Its Ed25519 key as the event states it.
    package let ed25519Key: String
    /// Whether it is in use.
    package let usage: PolicyServerUsage

    /// A naming of its parts.
    package init(server: ServerName, ed25519Key: String, usage: PolicyServerUsage) {
        self.server = server
        self.ed25519Key = ed25519Key
        self.usage = usage
    }
}

/// Whether a named policy server is in use.
package enum PolicyServerUsage: Sendable, Equatable {
    /// A user of the server has joined the room.
    case inUse
    /// No user of the server has joined, so the room does not use it ("Not in use").
    case notInUse
}
