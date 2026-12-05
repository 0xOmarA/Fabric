package import FabricCore
package import FabricStore
package import FabricSync
package import Foundation

/// How a conversation the account is in is named and pictured wherever a person reads it, by the sidebar's one rule:
/// its title from the stored summary's display name (`RoomTitle`), who it is drawn as (`ConversationFaces`: a direct
/// conversation its person, a group its first other member, a room itself), and the photo that face shows (the
/// person's member photo, `RoomSummaryRead.memberAvatar`, else the room's own). The space's conversation list reads it
/// so a conversation there looks as it does in the sidebar (the owner's report of 2026-11-24).
nonisolated package struct ConversationLook: Sendable, Equatable {
    /// The conversation's title.
    package let title: RoomTitle
    /// Who the conversation is drawn as.
    package let face: ConversationFace
    /// The photo the face shows, when there is one.
    package let photo: MxcUri?

    /// The look of `room` for the account's user `own`, nil while the store holds no summary of it.
    package static func read(_ room: RoomId, own: UserId, locale: Locale, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ConversationLook? {
        guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
            return nil
        }
        let face = try ConversationFaces.face(of: room, own: own, summary: summary, in: snapshot)
        let person: UserId? =
            switch face {
            case .person(let user): user
            case .group(let lead, _): lead
            case .personNotKnown, .room: nil
            }
        let memberPhoto = try person.flatMap { user throws(StoreFailure) in try RoomSummaryRead.memberAvatar(of: user, in: room, snapshot: snapshot) }
        let title = face == .person(own) ? .plain(try OwnConversation.name(of: own, in: room, snapshot: snapshot)) : RoomTitle(summary.displayName, locale: locale)
        return ConversationLook(title: title, face: face, photo: memberPhoto ?? summary.avatar)
    }
}
