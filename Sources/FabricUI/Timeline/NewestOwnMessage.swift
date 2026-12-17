package import FabricAccount
package import FabricCore
package import FabricPresentation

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
