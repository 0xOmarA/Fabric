package import FabricCore
package import FabricPresentation
internal import FabricSearch
package import FabricSync
package import Foundation

package struct SampleSearchPerson: Sendable {
    let user: UserId
    let name: String
    let direct: Bool
    let recent: Bool
    let photo: MxcUri?

    package init(user: UserId, name: String, direct: Bool = false, recent: Bool = false, photo: MxcUri? = nil) {
        self.user = user
        self.name = name
        self.direct = direct
        self.recent = recent
        self.photo = photo
    }
}

package struct SampleSearchRoom: Sendable {
    package let room: RoomId
    let name: String
    let alias: String
    let face: ConversationFace
    let anyoneMayJoin: Bool
    let members: Int
    let encrypted: Bool
    let recent: Bool

    package init(
        room: RoomId, name: String, alias: String, face: ConversationFace, anyoneMayJoin: Bool, members: Int, encrypted: Bool, recent: Bool = false
    ) {
        self.room = room
        self.name = name
        self.alias = alias
        self.face = face
        self.anyoneMayJoin = anyoneMayJoin
        self.members = members
        self.encrypted = encrypted
        self.recent = recent
    }

    var mark: SearchRoomMark {
        SearchRoomMark(face: face, space: false, anyoneMayJoin: anyoneMayJoin)
    }

    var direct: UserId? {
        face.person
    }

    var clause: String {
        alias.isEmpty ? name : "#\(alias):\(room.rawValue.split(separator: ":").last.map(String.init) ?? "")"
    }

    var shownName: String {
        mark == .publicRoom ? "#\(name)" : name
    }

    var conversation: SearchConversation {
        SearchConversation(
            room: room, name: name, mark: mark, line: encrypted ? .members(members) : .notEncrypted(members: members), membership: .joined,
            encrypted: encrypted)
    }
}

package struct SampleSearchMessage: Sendable {
    let event: EventId
    let room: RoomId
    let sender: UserId
    let sent: Date
    let text: String
    let thread: ThreadSelection
    let files: [SearchAttachment]
    let pinned: Bool
    let reacted: Bool
    let direct: Bool

    package init(
        event: EventId, room: RoomId, sender: UserId, sent: Date, text: String, thread: ThreadSelection = .main, files: [SearchAttachment] = [],
        pinned: Bool = false, reacted: Bool = false, direct: Bool = false
    ) {
        self.event = event
        self.room = room
        self.sender = sender
        self.sent = sent
        self.text = text
        self.thread = thread
        self.files = files
        self.pinned = pinned
        self.reacted = reacted
        self.direct = direct
    }

    var kinds: SearchMessageKinds {
        let facts: [(SearchMessageKind, Bool)] = [
            (.link, text.contains("https://") || text.contains("http://")), (.file, !files.isEmpty), (.image, files.contains { $0.kind == .visual }),
            (.reaction, reacted), (.pin, pinned), (.thread, thread != .main), (.direct, direct),
        ]
        return SearchMessageKinds(facts.filter(\.1).map(\.0))
    }
}
