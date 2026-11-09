package import FabricCore
package import FabricPresentation
internal import FabricSync

/// Edits in place with typed changes, kept while their conversation or thread is not shown (DESIGN.md C61), so leaving a
/// room or a thread never throws away what was typed into an edit: the edit comes back, beside the composer that
/// conversation or thread has then, once its message's row shows again. An edit whose message went away meanwhile
/// (removed, or a removal on its way) is dropped when its place shows again; an untouched edit is never kept.
///
/// ```swift
/// if editor.hasChanges { parked.park(editor) } else { editor.close() }
/// if let editor = parked.take(for: composer, in: timeline.displayed) { show(editor) }
/// ```
@MainActor
package final class ParkedInlineEdits {
    /// The kept edits, one per account, room and timeline.
    private var edits: [InlineEditPlace: InlineEditor] = [:]

    /// No edit kept.
    package init() {}

    /// Keeps `editor`, its suggestions panel closed, until its place shows again; it replaces an edit kept there before.
    package func park(_ editor: InlineEditor) {
        editor.close()
        edits[InlineEditPlace(editor.composer.model)] = editor
    }

    /// The edit kept for `composer`'s place once its message's row is among `displayed`, given to `composer`; `nil`
    /// while there is none or its row is not shown yet. A kept edit whose message went away is dropped.
    package func take(for composer: ComposerController, in displayed: [TimelineItem]) -> InlineEditor? {
        let place = InlineEditPlace(composer.model)
        guard let editor = edits[place], let item = displayed.first(where: { $0.id == .item(.event(editor.message.event)) }) else {
            return nil
        }
        edits[place] = nil
        guard case .message(let message) = item.content, message.header.authorship == .own, message.header.pendingRedaction == .none else {
            return nil
        }
        editor.reattach(to: composer)
        return editor
    }

    /// Forgets the edit kept for `composer`'s place: its room's composer gave way to a bar.
    package func drop(for composer: ComposerController) {
        edits[InlineEditPlace(composer.model)] = nil
    }

    /// Whether an edit is kept for `composer`'s place.
    package func holds(for composer: ComposerController) -> Bool {
        edits[InlineEditPlace(composer.model)] != nil
    }
}

/// Where an edit belongs: an account's room and the timeline it was edited in.
nonisolated struct InlineEditPlace: Hashable {
    /// The account's user.
    let own: UserId
    /// The room.
    let room: RoomId
    /// The main timeline or a thread.
    let timeline: ThreadSelection

    /// The place of `model`'s composer.
    @MainActor
    init(_ model: ComposerModel) {
        own = model.own
        room = model.room
        timeline = model.timeline
    }
}
