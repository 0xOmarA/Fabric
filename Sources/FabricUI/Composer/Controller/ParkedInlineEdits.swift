package import FabricCore
package import FabricPresentation
internal import FabricSync

/// Edits in place with typed changes, kept while their conversation or thread is not shown (DESIGN.md C61), so leaving a
/// room or a thread never throws away what was typed into an edit: the edit comes back, beside the composer that
/// conversation or thread has then, once its message's row shows again in the same account's timeline. An edit whose
/// message went away meanwhile (removed, or a removal on its way), or whose save was recorded while it was away, is
/// dropped when its place shows again; an untouched edit is never kept. The edits of an account that leaves go with it
/// (`drop(account:)`), so none keeps its session alive and none comes back to a later sign-in.
///
/// A card keeps at most `capacity` edits, each holding an edit composer of its own: keeping one more lets go of the one
/// kept longest, unsaved, so edits left in rooms and threads that are never opened again cannot pile up while the
/// account stays. An edit whose save is being recorded is never the one let go, since whether its text landed is not
/// known yet; while every older edit is saving, the card keeps one over its capacity until a save ends.
///
/// ```swift
/// if editor.hasChanges { parked.park(editor) } else { editor.close() }
/// if let editor = parked.take(at: timeline.key, for: composer, in: timeline.displayed) { show(editor) }
/// ```
@MainActor
package final class ParkedInlineEdits {
    /// How many edits a card keeps at most.
    package static let capacity = 10

    /// The kept edits, one per timeline (account, room, and main timeline or thread), the one kept longest first.
    private var edits: [InlineEditor] = []

    /// No edit kept.
    package init() {}

    /// Keeps `editor`, its suggestions panel closed, until its timeline shows again; it replaces an edit kept there
    /// before. Past `capacity`, the edit kept longest that is not saving goes.
    package func park(_ editor: InlineEditor) {
        editor.close()
        edits.removeAll { $0.timeline == editor.timeline }
        edits.append(editor)
        while edits.count > Self.capacity, let oldest = edits.indices.dropLast().first(where: { !edits[$0].isSaving }) {
            edits.remove(at: oldest)
        }
    }

    /// The edit kept for `timeline` once its message's row is among `displayed`, given to `composer`, the composer
    /// `timeline` shows now; `nil` while there is none or its row is not shown yet. A kept edit whose message went away,
    /// or which no longer edits (its save was recorded while it was away), is dropped.
    package func take(at timeline: TimelineKey, for composer: ComposerController, in displayed: [TimelineItem]) -> InlineEditor? {
        guard let index = edits.firstIndex(where: { $0.timeline == timeline }),
            let item = displayed.first(where: { $0.id == .item(.event(edits[index].message.event)) })
        else {
            return nil
        }
        let editor = edits.remove(at: index)
        guard editor.isEditing, case .message(let message) = item.content, message.header.authorship == .own, message.header.pendingRedaction == .none else {
            return nil
        }
        editor.reattach(to: composer)
        return editor
    }

    /// Forgets the edit kept for `timeline`: its room's composer gave way to a bar.
    package func drop(at timeline: TimelineKey) {
        edits.removeAll { $0.timeline == timeline }
    }

    /// Forgets every edit kept for `account`, which left (signed out or removed, DESIGN.md 3.19).
    package func drop(account: AccountKey) {
        edits.removeAll { $0.timeline.account == account }
    }

    /// Whether an edit is kept for `timeline`.
    package func holds(at timeline: TimelineKey) -> Bool {
        edits.contains { $0.timeline == timeline }
    }
}
