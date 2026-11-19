package import FabricCore

/// What the account's store says about the room of a call, which the call surfaces draw (DESIGN.md 3.25.3 to 3.25.5):
/// the peer's name, whether a call can be placed there (the ended window's Call Back), whether the room lets the user
/// answer there (the ring mirror's Accept), and the called account's name while two or more accounts are signed in (the
/// ring mirror's kind line).
///
/// The app reads them from the room's state, never from the room list, whose rows are a filtered first page: a peer
/// keeps its name whatever list, space or filter the window shows. They are read when a call appears and again at
/// every commit of the account's feed, so a power change or a member joining adds or removes Call Back and Accept while
/// the window or the mirror shows, without a new ring.
///
/// ```swift
/// coordinator.update(CallRoomFacts(peerName: UserText("Ava Chen"), placing: true, answering: true, account: nil), for: room)
/// ```
nonisolated package struct CallRoomFacts: Sendable, Equatable {
    /// The peer's disambiguated display name in the room (DC 9.3), when the room names the member.
    package let peerName: UserText?
    /// Whether a call can be placed in the room now (3.25.5's first row): Call Back is drawn only then.
    package let placing: Bool
    /// Whether the room lets the user send `m.call.answer` (3.25.5's second row): Accept is drawn only then.
    package let answering: Bool
    /// The called account's name, while two or more accounts are signed in.
    package let account: UserText?
    /// The identity whose picture the store read as the peer's.
    package let peer: UserId?
    /// The peer's picture in the conversation.
    package let peerPhoto: MxcUri?
    /// The account's picture in the conversation.
    package let ownPhoto: MxcUri?

    /// Facts from their parts.
    package init(
        peerName: UserText?, placing: Bool, answering: Bool, account: UserText?, peer: UserId? = nil,
        peerPhoto: MxcUri? = nil, ownPhoto: MxcUri? = nil
    ) {
        self.peerName = peerName
        self.placing = placing
        self.answering = answering
        self.account = account
        self.peer = peer
        self.peerPhoto = peerPhoto
        self.ownPhoto = ownPhoto
    }
}

/// Names from the room's facts, the peer's display name, falling back to `fallback` while the room names no one.
struct RoomFactsLabels: CallLabels {
    /// The peer's name in a room, when its facts hold one.
    let names: (RoomId) -> UserText?
    /// The photo of the counterpart, if decoded.
    let pictures: (CallCounterpart, RoomId) -> AvatarContent?
    /// The decoded photo of the signed-in person in this call.
    let ownPicture: () -> AvatarContent?
    /// The labels of the rest.
    let fallback: any CallLabels

    /// The room's peer name, else the fallback's name.
    func name(of counterpart: CallCounterpart, in room: RoomId) -> UserText {
        names(room) ?? fallback.name(of: counterpart, in: room)
    }

    /// The counterpart's photo, or their usual fallback.
    func avatar(of counterpart: CallCounterpart, in room: RoomId) -> AvatarContent {
        pictures(counterpart, room) ?? fallback.avatar(of: counterpart, in: room)
    }

    /// The fallback's own name.
    func ownName() -> UserText? {
        fallback.ownName()
    }

    /// The account's photo, or their usual fallback.
    func ownAvatar() -> AvatarContent? {
        ownPicture() ?? fallback.ownAvatar()
    }
}
