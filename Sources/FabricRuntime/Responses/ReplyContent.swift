package import FabricCore
package import FabricJSON

/// The content of an inline reply typed into a notification (PN 1.8.7): a plain `m.text` message whose body is the
/// typed text. This is the one runtime file that reads user text out of its wrapper (reveal allowlist, BB 7.3), and
/// only to put it into the command the owner encrypts; it is never logged.
///
/// ```swift
/// let content = ReplyContent.text(reply)        // {"msgtype": "m.text", "body": <text>}
/// ```
package enum ReplyContent {
    /// The `m.room.message` content of `text`.
    package static func text(_ text: UserText) -> JSONObject {
        JSONObject(members: [
            JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(text.revealForDisplay())),
        ])
    }
}
