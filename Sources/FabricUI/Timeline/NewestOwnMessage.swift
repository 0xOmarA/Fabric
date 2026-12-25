package import FabricAccount
package import FabricCore
package import FabricPresentation
internal import FabricRichText
internal import FabricStore
internal import FabricSync

/// Up in an empty composer (ES 1.8.6): which message it loads for editing, a pure reading of the rows the timeline
/// shows, so the rule is tested over plain rows and the pane only hands it the shown timeline.
///
/// The newest row that is the account's own text message and offers Edit under the account's and the room's rules is
/// the one; another member's later message never is, and nothing is offered when no own row offers Edit.
nonisolated package enum NewestOwnMessage {
    /// The newest own message of `items` (oldest first) that offers Edit with `capabilities` in a room whose rules are
    /// `room`, in the timeline `thread`, with the mentions its shown revision makes; none when no row qualifies.
    package static func lookup(
        in items: [TimelineItem], capabilities: AccountCapabilities, room: RowRoomCapabilities, thread: ThreadSelection
    ) -> EditableMessageLookup {
        for item in items.reversed() {
            if case .outgoing(let echo) = item.content, echo.kind == .message, echo.media == nil, echo.heldAct == nil {
                // Never walk past the message just sent to edit a different one. The server's
                // acceptance gives us the real target, even before sync places it in the room.
                guard let document = echo.document, let mentions = echo.editingMentions, !echo.writtenInOlderVersion,
                      TimelineRowAction.permits(.edit, own: true, capabilities: capabilities, room: room, forwarding: .unknown, thread: thread)
                else { return .none }
                let target: TimelineItemID
                switch echo.phase {
                case .sent(let event): target = .event(event)
                case .queued, .sending, .waiting: target = .outgoing(echo.transaction)
                case .uploading, .blocked, .withdrawn, .failed: return .none
                }
                return .message(EditableMessage(
                    target: target, document: MessageParagraphs.forEditing(document, body: echo.body), mentions: mentions, body: echo.body,
                    kind: echo.style == .emote ? .emote : echo.style == .notice ? .notice : .text))
            }
            guard case .message(let message) = item.content, message.header.authorship == .own,
                TimelineRowAction.available(for: item, capabilities: capabilities, room: room, thread: thread).contains(.edit)
            else {
                continue
            }
            return .message(EditableMessage(message))
        }
        return .none
    }
}

extension TimelineViewController {
    /// Up and Edit Last Message use the rows and permissions of this timeline.
    package var newestOwnMessage: EditableMessageLookup {
        guard let model else { return .none }
        return NewestOwnMessage.lookup(
            in: displayed, capabilities: model.capabilities.current, room: .read(model.roomCapabilities.current), thread: model.key.thread)
    }
}

extension TimelineItem {
    /// An accepted local message can be edited with its real event ID. It is still
    /// a local row for history, unread markers and receipts until the sync arrives.
    var editableEvent: EventId? {
        switch content {
        case .message(let message) where message.header.authorship == .own && message.header.pendingRedaction == .none:
            return message.header.event
        case .outgoing(let echo) where echo.kind == .message && echo.media == nil && echo.heldAct == nil:
            if case .sent(let event) = echo.phase { return event }
            return nil
        default: return nil
        }
    }
}
