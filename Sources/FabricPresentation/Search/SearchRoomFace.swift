package import FabricSync

nonisolated extension SearchRoomMark {
    /// The mark search draws for a conversation whose face the one rule gave (`ConversationFaces.face`, DESIGN.md C28):
    /// a space by its avatar; a person's, a group's or a not-yet-known person's conversation as the sidebar draws it;
    /// any other room by its join rule, `number` for one anyone may join and `lock` otherwise.
    package init(face: ConversationFace, space: Bool, anyoneMayJoin: Bool) {
        if space {
            self = .space
            return
        }
        switch face {
        case .person(let person): self = .person(person)
        case .group(let lead, _): self = .group(lead)
        case .personNotKnown: self = .personNotKnown
        case .room: self = anyoneMayJoin ? .publicRoom : .privateRoom
        }
    }
}
