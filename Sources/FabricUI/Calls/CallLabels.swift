package import FabricCore

/// How the call surfaces name the person a call is with.
///
/// The composition root supplies the room's disambiguated member names from the summary projection (DC 9.3);
/// the surfaces only ask. A name is user text, so the strings that embed it isolate it for bidirectional
/// rendering and never treat it as a format.
package protocol CallLabels {
    /// The name shown for `counterpart` of a call in `room`.
    func name(of counterpart: CallCounterpart, in room: RoomId) -> UserText
    /// The avatar shown for `counterpart` of a call in `room`.
    func avatar(of counterpart: CallCounterpart, in room: RoomId) -> AvatarContent
    /// The user's own name on their tile, when the surfaces know it; "You" otherwise.
    func ownName() -> UserText?
    /// The user's own avatar on their tile, when the surfaces know whose it is.
    func ownAvatar() -> AvatarContent?
}

extension CallLabels {
    /// The counterpart's avatar: a person's default avatar from their user ID, the room's monogram for anyone in it
    /// (C28).
    package func avatar(of counterpart: CallCounterpart, in room: RoomId) -> AvatarContent {
        switch counterpart {
        case .user(let user): return .defaultAvatar(userID: user.rawValue)
        case .anyMember: return .roomMonogram(roomID: room.rawValue, name: nil)
        }
    }

    /// No own name: the tile reads "You".
    package func ownName() -> UserText? {
        nil
    }

    /// No own avatar.
    package func ownAvatar() -> AvatarContent? {
        nil
    }
}

/// Names by user ID, the fallback of DC 9.3 while no member name is known.
package struct UserIdLabels: CallLabels {
    /// The signed-in user, whose default avatar their own tile shows.
    package let own: UserId?

    /// Labels that show identifiers, the own tile with `own`'s default avatar.
    package init(own: UserId? = nil) {
        self.own = own
    }

    /// The own user's default avatar.
    package func ownAvatar() -> AvatarContent? {
        own.map { .defaultAvatar(userID: $0.rawValue) }
    }

    /// The full user ID, or the room's ID for an invite that named nobody.
    package func name(of counterpart: CallCounterpart, in room: RoomId) -> UserText {
        switch counterpart {
        case .user(let user): UserText(user.rawValue)
        case .anyMember: UserText(room.rawValue)
        }
    }
}
