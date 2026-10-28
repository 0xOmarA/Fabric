package import FabricJSON

/// Whether a room is the homeserver's server-notices room, the one room where an `m.server_notice` message is
/// what it claims to be (DC 9.9; spec `server_notices.md`: the room carries the `m.server_notice` tag, and the
/// msgtype "outside of the server notice room must be ignored by clients").
///
/// The one definition of that rule. It lives here, below both of its readers, because FabricSync and FabricSearch
/// sit at the same level and neither may import the other: FabricSync reads the room's stored `m.tag` for the unread
/// counts, PN's ledger, the timeline, the thread surfaces and the room-list preview (`ServerNoticeRoom.of`), and
/// FabricSearch reads it at query time to hide a notice from local and server results (DC 14.2, CR-W6-15), so a
/// notice any member of another room sends is never counted, notified, previewed, listed or styled as the
/// homeserver's.
///
/// ```swift
/// if ServerNoticeRoom(tagNames: content.tags?.map(\.name) ?? []).ignores(kind) { hide() }
/// ```
package enum ServerNoticeRoom: Sendable, Equatable {
    /// The room carries the `m.server_notice` tag: its notices are ordinary messages.
    case tagged
    /// The room lacks the tag: an `m.server_notice` message in it is ignored.
    case untagged

    /// The `msgtype` of a server notice.
    package static let messageType = "m.server_notice"

    /// The status a room's tag names give.
    package init(tagNames: some Sequence<TagName>) {
        self = tagNames.contains(.serverNotice) ? .tagged : .untagged
    }

    /// The status a room's `m.tag` content gives; an absent document has no tags.
    package init(_ content: TagContent?) {
        self.init(tagNames: (content?.tags ?? []).map(\.name))
    }

    /// Whether this room ignores its server notices: only an untagged room does. A reader that already knows a message
    /// is a server notice (the search index records that, not the content) asks this.
    package var ignoresServerNotices: Bool {
        self == .untagged
    }

    /// Whether this room ignores an event of `type` with `content`: only an `m.room.message` whose `msgtype` is
    /// `m.server_notice` in an untagged room is ignored.
    package func ignores(type: String, content: JSONView?) -> Bool {
        guard ignoresServerNotices, type == "m.room.message" else {
            return false
        }
        return (try? content?["msgtype"]?.string()) == Self.messageType
    }

    /// Whether this room ignores a message of `kind`: only a server notice in an untagged room is ignored.
    package func ignores(_ kind: MessageKind) -> Bool {
        guard case .serverNotice = kind else {
            return false
        }
        return ignoresServerNotices
    }
}
