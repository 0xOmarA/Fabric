internal import FabricCore
package import FabricJSON
package import FabricProtocol
internal import FabricStore

/// The room-version rules a room's state content is validated with (DC 6.6 `writeKey`), resolved from the
/// room's `m.room.create`.
///
/// Only power levels and the create event itself depend on the version. While the version is not known (no
/// create event yet, or a version this build does not know), content is validated with version 1's rules,
/// which accept every value form any version accepts, so nothing valid in the room's real version is called
/// invalid; when a create event later names a known version, the room's power levels are validated again
/// (`RoomStateWriter.revalidate`).
///
/// ```swift
/// let resolved = try StateValidationRules.resolve(create: blockCreate, room: nid, in: txn)
/// let validity = resolved.rules.validateStateContent(type: item.type, content: view)
/// ```
package struct StateValidationRules: Sendable, Hashable {
    /// The rules applied.
    package let rules: RoomVersionRules
    /// Where they came from.
    package let basis: RulesBasis

    /// The rules of the create event in `create` when it reads, else of the room's stored create event.
    static func resolve(create: StateItem?, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> StateValidationRules
    {
        if let create, case .decoded(let content) = create.content, let version = version(of: content) {
            return StateValidationRules(version: version)
        }
        return try stored(room: room, in: txn)
    }

    /// The rules of the room's stored create event in this transaction or snapshot.
    static func stored<T: RoomStateQuerying & ~Copyable>(room: RoomNid, in txn: borrowing T) throws(StoreFailure)
        -> StateValidationRules
    {
        let row = try txn.query(StateContentQuery.byKey, Parameters(room, StateTypes.create, "")).first
        guard let row, case .valid = row.validity, let content = try? RawJSON(bytes: row.raw).document().root["content"],
            let version = version(of: content)
        else {
            return StateValidationRules(version: .none)
        }
        return StateValidationRules(version: version)
    }

    /// The version a create content names: `room_version`, version 1 when absent (spec `m.room.create`).
    package static func version(of content: JSONView) -> RoomVersion? {
        guard let decoded = try? RoomCreateContent(json: content) else {
            return nil
        }
        return decoded.roomVersion.map(RoomVersion.init) ?? .implied
    }

    /// The rules for a resolved version, or the fallback.
    private init(version: RoomVersion?) {
        switch version {
        case .known(let known):
            rules = known.rules
            basis = .roomVersion(known)
        case .unknown, .none:
            rules = KnownRoomVersion.v1.rules
            basis = .versionNotKnown
        }
    }
}

/// Where a room's validation rules came from.
package enum RulesBasis: Sendable, Hashable {
    /// The room's create event names this known version.
    case roomVersion(KnownRoomVersion)
    /// No create event is known, or it names a version this build does not know: version 1's lenient rules.
    case versionNotKnown
}
