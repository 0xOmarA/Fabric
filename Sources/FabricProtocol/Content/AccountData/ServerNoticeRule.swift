/// The spec's server-notices rule (`server_notices.md`): "Clients can identify the server notices room by the
/// `m.server_notice` tag on the room", and "events with a `m.server_notice` `msgtype` outside of the server notice room
/// must be ignored by clients" (DC 9.9).
///
/// The one definition of both facts. It lives here, below its readers, because FabricSync and FabricSearch sit at the
/// same level and neither may import the other: FabricSync's `ServerNoticeRoom` asks it for the counts, PN's ledger,
/// the timeline, the thread surfaces, the room-list preview and the pinned and active-notice reads, and FabricSearch's
/// query asks it to hide a notice from local and server results outside the notices room (DC 14.2, CR-W6-15).
///
/// ```swift
/// let isNoticeRoom = ServerNoticeRule.marksNoticeRoom(tagNames: content.tags?.map(\.name) ?? [])
/// ```
package enum ServerNoticeRule {
    /// The `msgtype` of a server notice.
    package static let messageType = "m.server_notice"

    /// Whether a room whose `m.tag` names `tagNames` is the server-notices room.
    package static func marksNoticeRoom(tagNames: some Sequence<TagName>) -> Bool {
        tagNames.contains(.serverNotice)
    }

    /// Whether a room whose `m.tag` content is `content` (nil: the room has no `m.tag` document) is the server-notices
    /// room.
    package static func marksNoticeRoom(_ content: TagContent?) -> Bool {
        marksNoticeRoom(tagNames: (content?.tags ?? []).map(\.name))
    }
}
