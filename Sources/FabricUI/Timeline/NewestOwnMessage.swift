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
                // Never walk past a message just sent and edit an earlier one by mistake.
                guard TimelineRowAction.available(for: item, capabilities: capabilities, room: room, thread: thread).contains(.edit),
                    let message = item.editableMessage
                else { return .none }
                return .message(message)
            }
            if case .message = item.content,
                TimelineRowAction.available(for: item, capabilities: capabilities, room: room, thread: thread).contains(.edit),
                let message = item.editableMessage {
                return .message(message)
            }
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

extension OutgoingEchoItem {
    nonisolated var editTarget: TimelineItemID? {
        guard kind == .message, media == nil, heldAct == nil, document != nil, editingMentions != nil, !writtenInOlderVersion else { return nil }
        switch phase {
        case .sent(let event): return .event(event)
        case .queued, .sending, .waiting: return .outgoing(transaction)
        case .uploading, .blocked, .withdrawn, .failed: return nil
        }
    }
}

extension TimelineItem {
    /// The row menu and Up must open the same text, even before sync places the message.
    nonisolated package var editableMessage: EditableMessage? {
        switch content {
        case .message(let message) where message.header.authorship == .own && message.header.pendingRedaction == .none:
            return EditableMessage(message)
        case .outgoing(let echo):
            guard let target = echo.editTarget, let document = echo.document, let mentions = echo.editingMentions else { return nil }
            return EditableMessage(
                target: target, document: MessageParagraphs.forEditing(document, body: echo.body), mentions: mentions, body: echo.body,
                kind: echo.style == .emote ? .emote : echo.style == .notice ? .notice : .text)
        default: return nil
        }
    }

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
