package import FabricCore
package import FabricJSON

/// The creators of a room and what being a creator means in its version (spec v12 "room creators";
/// DC 9.7).
///
/// In every version the create event's `sender` is the creator (clients rely on `sender`, never on the
/// pre-v11 `content.creator`). In version 12 the creators also include `content.additional_creators`, and
/// all of them stand above every integer power level; in earlier versions the creator is an ordinary user
/// whose level comes from `m.room.power_levels` (100 while the room has none).
///
/// ```swift
/// let creators = try rules.creators(createSender: createEvent.sender, content: createEvent.content.view)
/// let power = levels.effectivePower(of: user, creators: creators)
/// ```
package struct RoomCreators: Sendable, Equatable {
    /// The creators: the create event's sender first, then `additional_creators` in order (version 12 only),
    /// without repetitions.
    package let users: [UserId]
    /// What being a creator means in the room's version.
    package let privilege: CreatorPrivilege

    /// Whether `user` is a creator.
    package func contains(_ user: UserId) -> Bool {
        users.contains(user)
    }
}

/// Deriving the creators from the create event.
extension RoomVersionRules {
    /// The creators of a room of this version from its `m.room.create` event's `sender` and `content`.
    ///
    /// Version 12 refuses `additional_creators` that is not an array of user IDs (spec v12 auth rule 1.4); the
    /// server would have rejected such a create event, so a client that sees one has a malformed create
    /// event. Earlier versions ignore the key.
    package func creators(createSender: UserId, content: JSONView) throws(CreateContentError) -> RoomCreators {
        guard content.kind == .object else {
            throw .contentNotAnObject
        }
        guard features.contains(.additionalCreators), let additional = content["additional_creators"] else {
            return RoomCreators(users: [createSender], privilege: creatorPrivilege)
        }
        guard let elements = try? additional.elements() else {
            throw .additionalCreatorsNotAnArray
        }
        var users = [createSender]
        for (offset, element) in elements.enumerated() {
            guard let user = try? UserId(json: element) else {
                throw .invalidAdditionalCreator(index: offset)
            }
            if !users.contains(user) {
                users.append(user)
            }
        }
        return RoomCreators(users: users, privilege: creatorPrivilege)
    }
}

/// Why a create event's content does not yield creators.
package enum CreateContentError: Error, Sendable, Equatable {
    /// The content is not an object.
    case contentNotAnObject
    /// Version 12: `additional_creators` is present but not an array.
    case additionalCreatorsNotAnArray
    /// Version 12: the element at `index` of `additional_creators` is not a user ID.
    case invalidAdditionalCreator(index: Int)
}
