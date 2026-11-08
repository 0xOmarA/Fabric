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
}

extension CallLabels {
    /// The counterpart's monogram: the hue from its user ID, the initials from its name (C28).
    package func avatar(of counterpart: CallCounterpart, in room: RoomId) -> AvatarContent {
        let name = self.name(of: counterpart, in: room).revealForDisplay()
        switch counterpart {
        case .user(let user): return .personMonogram(userID: user.rawValue, name: name == user.rawValue ? nil : name)
        case .anyMember: return .roomMonogram(roomID: room.rawValue, name: nil)
        }
    }
}

/// Names by user ID, the fallback of DC 9.3 while no member name is known.
package struct UserIdLabels: CallLabels {
    /// Labels that show identifiers.
    package init() {}

    /// The full user ID, or the room's ID for an invite that named nobody.
    package func name(of counterpart: CallCounterpart, in room: RoomId) -> UserText {
        switch counterpart {
        case .user(let user): UserText(user.rawValue)
        case .anyMember: UserText(room.rawValue)
        }
    }
}

/// Names from the room's title, the other member's display name in a one-to-one room, falling back to `fallback`.
struct RoomNameLabels: CallLabels {
    /// The room's name, when known.
    let names: (RoomId) -> UserText?
    /// The labels of the rest.
    let fallback: any CallLabels

    /// The room's name for a call with one user, else the fallback's name.
    func name(of counterpart: CallCounterpart, in room: RoomId) -> UserText {
        names(room) ?? fallback.name(of: counterpart, in: room)
    }
}
