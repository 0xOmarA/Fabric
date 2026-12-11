internal import AppKit
internal import FabricAPI
package import FabricCore
package import FabricPresentation
internal import FabricStrings
internal import os

/// A notification's Reply that could not be recorded (the store or the inbox could not take it) is never dropped: its
/// conversation opens with the text in the message box and the box says it was not sent (ES 1.8.6; PN 1.8.7).
extension MainWindowController {
    /// Shows `destination`'s conversation, in the reply's thread, and puts `text` after its draft in the message box.
    package func keepUnsentReply(_ text: UserText, at destination: Destination) {
        switch destination {
        case .event(let account, let room, _, let thread):
            show(room, of: account, anchor: .liveEnd, thread: thread, record: .room(account, room)) { [weak self] session in
                session.keepUnsentReply(text) { self?.sayReplyNotKept(text) }
            }
        case .room(let account, .room(let room), _), .call(let account, let room, _, _), .callBack(let account, let room):
            show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room)) { [weak self] session in
                session.keepUnsentReply(text) { self?.sayReplyNotKept(text) }
            }
        case .room, .link, .chat, .user, .settings, .invitation, .unavailableNotifiedMessage:
            navigate(to: destination)
            sayReplyNotKept(text)
        }
    }

    /// Says that a notification's Reply was not sent and cannot go back into its conversation now, with its text, so it
    /// can still be copied.
    package func sayReplyNotKept(_ text: UserText) {
        Log.ui.error("a notification reply could not be put back into its conversation; it is said with its text")
        parts.prompts.inform(L10n.appReplyNotKept(reply: text), on: window)
    }
}
